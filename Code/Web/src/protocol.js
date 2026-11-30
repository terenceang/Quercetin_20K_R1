// ============================================================================
//  protocol.js -- the host side of the Apple_TN20K UART protocol
//
//  Plain JS with JSDoc types rather than TS, so `node --test` can import the
//  exact same code the browser bundles. Anything in here that both the bridge
//  and the app need to agree on byte for byte lives in this file.
//
//  See src/input_controller.v for the other end.
// ============================================================================

/** Input packet constants — SSOT mirror of Code/Firmware/src/q2e_protocol.h (enforced by Tools/check_ssot.py). */
export const PKT_LEADER_KEY = 0xfe
export const PKT_LEADER_SPECIAL = 0xff
export const PKT_SPECIAL_GAMEPAD = 0x01
export const PKT_SPECIAL_RESET = 0x03
export const PKT_SPECIAL_KEYS_UP = 0x04
export const PKT_SPECIAL_MOUSE = 0x05
export const PKT_BTN_PB0 = 0x01
export const PKT_BTN_PB1 = 0x02
export const PKT_BTN_PB2 = 0x04
export const PKT_BTN_MASK = 0x07
export const PKT_RESET_HELD = 0x08
export const PKT_MOUSE_BTN_MASK = 0x03
export const PKT_MOUSE_DELTA_MAX = 127
export const PKT_PADDLE_CENTER = 0x80

/**
 * A key packet: the final 7-bit Apple II key code plus the paddle button bits
 * that were down with it, so Open/Solid-Apple press the game buttons the way
 * they do on real hardware.
 *
 * The code is already shifted. On a real //e the keyboard PROM (341-0132-D)
 * turns a key position plus the shift and caps-lock lines into the character
 * in $C000, and the ROMs take D6-D0 as final, so the sender owns that job.
 */
export function encodeKey(code, buttons = 0) {
  return Uint8Array.from([PKT_LEADER_KEY, code & 0x7f, buttons & PKT_BTN_MASK])
}

/**
 * All keys up: FF 04. Drops any-key-down ($C010 bit 7), which a key packet
 * holds until this arrives (a plain ASCII key has no release, so it times out).
 */
export function encodeKeysUp() {
  return Uint8Array.from([PKT_LEADER_SPECIAL, PKT_SPECIAL_KEYS_UP])
}

/**
 * The RESET key: FF 03 <b>, bit 3 = RESET held, bits 0-2 = the paddle buttons
 * (the ROM reads Open/Solid-Apple just after RESET is released). A real //e's
 * RESET only acts with CONTROL down; the caller enforces that.
 */
export function encodeReset(down, buttons = 0) {
  return Uint8Array.from([
    PKT_LEADER_SPECIAL,
    PKT_SPECIAL_RESET,
    (down ? PKT_RESET_HELD : 0) | (buttons & PKT_BTN_MASK),
  ])
}

/**
 * A console command line for the ESP32 (fpga_serial.c). Ctrl+U first: it
 * clears any half-typed line the console is holding, so stray characters
 * cannot prefix the command.  LF alone: the parser acts on the first of CR or
 * LF, so the LF of a CRLF would become FILE_WRITE's first data byte.
 */
export function encodeCommand(s) {
  return new TextEncoder().encode(`\x15${s}\n`)
}

/** A gamepad packet: PB0/PB1/PB2 in the low three bits, then two paddles. */
export function encodeGamepad(buttons, x, y) {
  return Uint8Array.from([
    PKT_LEADER_SPECIAL,
    PKT_SPECIAL_GAMEPAD,
    buttons & PKT_BTN_MASK,
    clampPaddle(x),
    clampPaddle(y),
  ])
}

/** A mouse packet: FF 05 <buttons[1:0]> <dx> <dy> (signed 8-bit deltas). */
export function encodeMouse(buttons, dx, dy) {
  const clampDelta = (v) => {
    const n = Math.round(Number(v))
    if (!Number.isFinite(n)) return 0
    return (n < -PKT_MOUSE_DELTA_MAX ? -PKT_MOUSE_DELTA_MAX : n > PKT_MOUSE_DELTA_MAX ? PKT_MOUSE_DELTA_MAX : n) & 0xff
  }
  return Uint8Array.from([
    PKT_LEADER_SPECIAL,
    PKT_SPECIAL_MOUSE,
    buttons & PKT_MOUSE_BTN_MASK,
    clampDelta(dx),
    clampDelta(dy),
  ])
}

export function clampPaddle(v) {
  const n = Math.round(Number(v))
  if (!Number.isFinite(n)) return PADDLE_CENTER
  return n < 0 ? 0 : n > 255 ? 255 : n
}

/** The centre the paddles rest at (also the RTL's reset value, $80). */
export const PADDLE_CENTER = PKT_PADDLE_CENTER

// ---------------------------------------------------------------------------
// Console markers
// ---------------------------------------------------------------------------

/**
 * The two log lines the firmware writes when the drives moved (a2_disk.c:
 * a2_disk_mount / a2_disk_unmount / a2_disk_init).  The disk pane refreshes off
 * them because the API has no "drives changed" event and another client or the
 * console can move a disk.  This is wire text: change it on both sides or the
 * pane quietly goes stale.
 */
export const LOG_DRIVES_MOUNTED = 'A2 drives mounted'
export const LOG_DRIVES_CHANGED = 'A2 drives changed'

/** Does this console line say the drives moved? */
export function saysDrivesChanged(line) {
  return line.includes(LOG_DRIVES_MOUNTED) || line.includes(LOG_DRIVES_CHANGED)
}

/**
 * What the board answers a `frame` console command with (fpga_serial.c): four
 * lines starting "RX_FRAME: ".  This is the identity probe: it needs no
 * debugger, it exists on every image, and it only reads the last SPI frame.
 * Used to confirm the port and to pick the right FT2232C channel.
 */
export const PROBE_TEXT = 'RX_FRAME:'

// ---------------------------------------------------------------------------
//  W (screen dump) framing
//
//    $SS <flags>   one flag byte, then the whole 1 KB text page as hex
//    $GF           four rows of 40 bytes as hex: lo-res rows 20-23
//    $SEND         end of the dump
//
//  All hex text so `picocom` shows something readable too.
// ---------------------------------------------------------------------------

export const SCR_TEXT_ROWS = 24
export const SCR_COLS = 40
export const SCR_GFX_ROWS = 4
export const SCR_GFX_ROW_BYTES = 40
/**
 * The W command streams the text page *contiguously* -- all 1024 bytes of
 * $0400-$07FF in memory order, the 64 interleaving holes included -- even
 * though only 24x40 = 960 of them are on screen: the Apple II interleaves the
 * page into three groups of eight rows 128 bytes apart. Use textPageIndex()
 * to go from a row and column to a byte in that stream.
 */
export const SCR_TEXT_BYTES = 1024
export const SCR_GFX_BYTES = SCR_GFX_ROWS * SCR_GFX_ROW_BYTES
export const SCR_HGR_BYTES = 8192
export const SCR_HGR_SCANLINES = 192

/**
 * Byte offset of a scanline in the Apple II Hi-Res interleaved framebuffer.
 * base + glyphRow * 0x400 + (row & 7) * 128 + groupOffset
 */
export function hgrScanlineOffset(y) {
  const textRow = Math.floor(y / 8)
  const glyphRow = y % 8
  const rgo = Math.floor(textRow / 8) * 40
  const rowOffset = (textRow & 7) * 128 + rgo
  return glyphRow * 0x400 + rowOffset
}

/**
 * Byte offset of a text cell within the contiguous page dump.
 *
 * The same interleaving video_generator.v does:
 *   vram_addr = base_page + (row & 7) * 128 + (row >= 8 ? 40 : row >= 16 ? 80 : 0) + col
 */
export function textPageIndex(row, col) {
  const group = row >= 16 ? 0x50 : row >= 8 ? 0x28 : 0x00
  return ((row & 7) << 7) + group + col
}

/** Bit layout of the $SS flags byte. */
export const SCR_FLAG = {
  TEXT: 1 << 0,
  PAGE2: 1 << 1,
  MIXED: 1 << 2,
  HIRES: 1 << 3,
  PLL: 1 << 4,
  DHIRES: 1 << 5,
  COL80: 1 << 6,
  PARTIAL: 1 << 7, // aux RAM unreadable: the image has the main half only
}

/**
 * Parse a hex run of `count` bytes. Tolerant of whitespace and of the frame
 * arriving in several chunks, because at 115200 a 1 KB dump arrives as ~150
 * separate serial reads. stream.js keeps its own accumulated version (it pads
 * a partially filled page rather than rejecting it), so this is only a helper
 * for tools and tests.
 */
export function parseHexChunk(s, count) {
  const out = new Uint8Array(count)
  let n = 0
  const clean = s.replace(/[^0-9A-Fa-f]/g, '')
  for (let i = 0; i + 1 < clean.length && n < count; i += 2) {
    out[n++] = parseInt(clean.slice(i, i + 2), 16)
  }
  return n === count ? out : null
}
