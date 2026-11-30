// ============================================================================
//  stream.js -- parsing what comes back from the Apple //e
//
//  Everything shares one UART: COUT from the Apple, the console echo, the API
//  answers and the screen-dump framing, so this classifies as it goes rather
//  than assuming which is which. Anything unrecognised is console text, which
//  is the right default -- it is the only thing the Apple II itself ever sends.
//
//  Line-oriented, because every frame the firmware emits is CRLF-delimited and
//  the only non-line thing is the screen dump, which is a long run of hex.
//
//  Plain JS so `node --test` can drive it with real byte sequences.
// ============================================================================

import {
  SCR_TEXT_ROWS,
  SCR_COLS,
  SCR_TEXT_BYTES,
  SCR_FLAG,
  textPageIndex,
  PROBE_TEXT,
} from './protocol.js'

/**
 * $SS <flags>, the 1 KB text page, $IM PNG|BMP and the encoded image from the
 * capture engine (a2_screencap.c), both as hex; $SEND ends it.
 *
 * The text page goes down the wire in memory order, interleaving holes
 * included, so all 1024 bytes arrive as hex.
 */
const HEX_RUN = SCR_TEXT_BYTES * 2

function hexBytes(hex) {
  const out = new Uint8Array(hex.length >> 1)
  for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.substr(i * 2, 2), 16)
  return out
}

const MAX_HISTORY = 256

export class AppleStream {
  constructor() {
    /** @type {string} */
    this.line = ''
    /** @type {string[]} */
    this.text = []
    /** @type {Array<object>} */
    this.events = []

    this.cr = false // saw CR, so the next LF is part of the same line ending
    this.sscNext = 0 // a 1E/1F marker was the last byte: the next is the card's
    this.prnNext = false // a 1C marker was the last byte: the next is a printer byte

    // screen frame accumulation
    this.frame = null
    // an API answer in progress (api.js)
    this.api = null

    /** @type {{text: string[], events: object[]} | null} */
    this.sink = null
  }

  /** Take bytes off the wire. Returns what to show the user this tick. */
  push(bytes) {
    const out = { text: [], events: [] }
    this.sink = out
    try {
      for (const b of bytes) this.char(b)
    } finally {
      this.sink = null
    }
    return out
  }

  emit(event) {
    if (this.sink) {
      this.sink.events.push(event)
      return
    }
    this.events.push(event)
    if (this.events.length > MAX_HISTORY) this.events.shift()
  }

  say(s) {
    if (this.sink) {
      this.sink.text.push(s)
      return
    }
    this.text.push(s)
    if (this.text.length > MAX_HISTORY) this.text.shift()
  }

  char(b) {
    // The Super Serial Card's line (src/serial_debugger.v): 1E <byte> is a
    // byte the Apple sent through slot 1, 1F <st> its DTR (bit 6) and baud
    // (bits 3:0).  Nothing else the board sends is 1E or 1F, and a raw sector
    // transfer does not come through here (disk.js takes the link for it).
    if (this.sscNext) {
      const k = this.sscNext
      this.sscNext = 0
      this.emit(k === 0x1e ? { t: 'ssc', b } : { t: 'sscst', dtr: Boolean(b & 0x40), baud: b & 15 })
      return
    }
    if (this.prnNext) {
      this.prnNext = false
      this.emit({ t: 'prn', b })
      return
    }
    if (b === 0x1e || b === 0x1f) {
      this.sscNext = b
      return
    }
    if (b === 0x1c) {
      this.prnNext = true
      return
    }
    if (b === 0x0d) {
      this.cr = true
      this.endLine()
      return
    }
    if (b === 0x0a) {
      // The firmware sends CR then LF as two separate bytes, possibly in
      // different reads, so a bare LF right after a CR is the other half of
      // the same line ending and is not a line of its own.
      if (!this.cr) this.endLine()
      this.cr = false
      return
    }
    this.cr = false
    if (b === 0x08) {
      this.line = this.line.slice(0, -1)
      return
    }
    if (b === 0x07) {
      this.emit({ t: 'bell' })
      return
    }
    if (b >= 0x20 && b <= 0x7e) {
      this.line += String.fromCharCode(b)
      // Guard against a runaway stream with no line endings.
      if (this.line.length > 4096) this.endLine()
      return
    }
    // Anything else is not something a terminal shows.
  }

  endLine() {
    const raw = this.line
    this.line = ''
    this.classify(raw)
  }

  classify(line) {
    const s = line.trim()

    // --- an API answer ----------------------------------------------------
    if (this.api) {
      if (s.startsWith('$APH ')) {
        const at = s.indexOf(': ')
        this.api.headers[s.slice(5, at).toLowerCase()] = s.slice(at + 2)
      } else if (s.startsWith('$APE ')) {
        const a = this.api
        this.api = null
        this.emit({ ...a, t: 'api', data: hexBytes(a.hex.join('')), hex: undefined })
      } else if (/^[0-9A-F]+$/.test(s)) {
        this.api.hex.push(s)
      }
      return
    }
    const api = /^\$API (\d+) (\d+) (\S+) (\d+) ([0-9A-F]{8})$/.exec(s)
    if (api) {
      this.api = {
        id: Number(api[1]),
        status: Number(api[2]),
        type: api[3],
        len: Number(api[4]),
        crc: parseInt(api[5], 16),
        headers: {},
        hex: [],
      }
      return
    }

    // --- a screen dump in progress, or starting --------------------------
    if (this.frame) {
      if (s.startsWith('$IM ')) {
        this.frame.mime = s.slice(4).trim() === 'PNG' ? 'image/png' : 'image/bmp'
        return
      }
      if (s === '$SEND') {
        this.finishFrame()
        return
      }
      if (this.frame.mime) {
        this.frame.img.push(s)
        return
      }
      // text rows, or the space the firmware emits before the first one
      this.frame.text += s
      if (this.frame.text.length >= HEX_RUN) this.frameText()
      return
    }

    if (s.startsWith('$SS ')) {
      const flags = parseInt(s.slice(4, 6), 16)
      this.frame = {
        flags: Number.isFinite(flags) ? flags : 0,
        // the firmware carries on with the first 40 bytes on this same line
        text: s.slice(6).replace(/\s+/g, ''),
        img: [],
        mime: '',
        rows: 0,
      }
      if (this.frame.text.length >= HEX_RUN) this.frameText()
      return
    }

    // --- the connection probe's answer, which is not for the user ---------
    if (s.startsWith(PROBE_TEXT)) return

    // --- anything else is the Apple II talking ----------------------------
    if (s !== '' || line !== '') this.say(line)
  }

  frameText() {
    if (!this.frame || this.frame.rows) return
    const hex = this.frame.text.slice(0, HEX_RUN)
    // Memory order, exactly as the firmware read it out of $0400-$07FF: the
    // 64 interleaving holes are on the wire too. Callers index the page with
    // textPageIndex.
    const page = new Uint8Array(SCR_TEXT_BYTES)
    const shown = Math.min(Math.floor(hex.length / 2), SCR_TEXT_BYTES)
    for (let i = 0; i < shown; i++) page[i] = parseInt(hex.substr(i * 2, 2), 16) || 0
    this.frame.page = page
    this.frame.rows = 1
  }

  finishFrame() {
    const f = this.frame
    this.frame = null
    if (!f) return
    if (!f.page && f.text) {
      const hex = f.text.replace(/[^0-9A-Fa-f]/g, '')
      const page = new Uint8Array(SCR_TEXT_BYTES)
      const count = Math.min(Math.floor(hex.length / 2), SCR_TEXT_BYTES)
      for (let i = 0; i < count; i++) page[i] = parseInt(hex.substr(i * 2, 2), 16) || 0
      f.page = page
    }
    const flags = f.flags
    this.emit({
      t: 'screen',
      flags,
      text: Boolean(flags & SCR_FLAG.TEXT),
      page2: Boolean(flags & SCR_FLAG.PAGE2),
      mixed: Boolean(flags & SCR_FLAG.MIXED),
      hires: Boolean(flags & SCR_FLAG.HIRES),
      dhires: Boolean(flags & SCR_FLAG.DHIRES),
      col80: Boolean(flags & SCR_FLAG.COL80),
      pll: Boolean(flags & SCR_FLAG.PLL),
      page: f.page ?? new Uint8Array(SCR_TEXT_BYTES),
      partial: Boolean(flags & SCR_FLAG.PARTIAL),
      image: hexBytes(f.img.join('')),
      mime: f.mime || 'image/png',
    })
  }

  /**
   * Unpack a dumped page into 24 rows of 40 cells.
   *
   * The dump is in memory order ($0400 upward, interleaving holes included),
   * so each cell comes out through textPageIndex -- the same interleaving
   * video_generator.v reads the page with.
   * Each cell is { code }, the stored byte whole: bits 7 and 6 are what pick
   * normal, inverse or flashing glyphs, through the same character-ROM address
   * the RTL makes, so they are not split off here.
   */
  static cells(page) {
    const rows = []
    for (let r = 0; r < SCR_TEXT_ROWS; r++) {
      const row = []
      for (let c = 0; c < SCR_COLS; c++) {
        const b = page[textPageIndex(r, c)]
        row.push({ code: b })
      }
      rows.push(row)
    }
    return rows
  }
}

/** Roll a decoded frame into one line per text row, for copying. */
export function screenToText(page, glyphs) {
  const out = []
  for (const row of AppleStream.cells(page)) {
    out.push(
      row
        .map((c) => glyphFor(glyphs, c.code))
        .join('')
        .replace(/[ ]+$/, ''),
    )
  }
  return out
}

/**
 * The character a cell code renders as. The //e character ROM has 256
 * glyphs, but without the generated table the best we can do is ASCII, and a
 * code outside printable ASCII is a blank on screen rather than a control
 * character.
 */
export function glyphFor(glyphs, code) {
  if (glyphs) return glyphs[code] ?? ' '
  if (code < 0x20 || code > 0x7e) return ' '
  return String.fromCharCode(code)
}
