// ============================================================================
//  transfer.js -- a file to or from the card over USB, packet by packet
//
//  The CH340 can lose a USB packet and nothing can pause the board, so every
//  packet carries a CRC and a bad one is simply asked for again. The board side
//  is handle_file_write and handle_file_read in fpga_serial.c.
//
//    packet:   offset u32, crc32(offset + data) u32, up to 4096 bytes of data
//    upload:   we send a packet; the board answers 'A' next ~next
//    download: we send 'R' offset ~offset; the board sends that packet
//
//  Plain JS, and the link is passed in, so node --test can drive it with a fake.
// ============================================================================

import { crc32 } from './api.js'
import { encodeCommand } from './protocol.js'
import { BAUD } from './serial-link.js'

const PACKET = 4096
const TRIES = 20
const HEAD = 8
/** As long as a whole packet could take there and back, and a moment more. */
const WAIT_MS = (2 * (PACKET + HEAD) * 10 * 1000) / BAUD + 100

const sleep = (ms) => new Promise((r) => setTimeout(r, ms))

function u32(n) {
  const b = new Uint8Array(4)
  new DataView(b.buffer).setUint32(0, n >>> 0, true)
  return b
}

function readU32(b, at) {
  return new DataView(b.buffer, b.byteOffset, b.length).getUint32(at, true)
}

/** What the board sends, for code that wants to wait for it. */
class Rx {
  constructor(pass) {
    this.pass = pass // while talking in lines, the app's console still sees them
    this.text = false
    this.buf = new Uint8Array(0)
    this.wake = null
    this.feed = (bytes) => {
      if (this.text) this.pass(bytes)
      const all = new Uint8Array(this.buf.length + bytes.length)
      all.set(this.buf)
      all.set(bytes, this.buf.length)
      this.buf = all
      this.wake?.()
    }
  }

  clear() {
    this.buf = new Uint8Array(0)
  }

  /** Waits until ready() gives something that isn't null; null if it never does. */
  async until(ready, ms) {
    const end = Date.now() + ms
    for (;;) {
      const got = ready()
      if (got !== null) return got
      const left = end - Date.now()
      if (left <= 0) return null
      await new Promise((resolve) => {
        const t = setTimeout(resolve, left)
        this.wake = () => {
          clearTimeout(t)
          resolve()
        }
      })
      this.wake = null
    }
  }

  take(n, ms) {
    return this.until(() => {
      if (this.buf.length < n) return null
      const out = this.buf.slice(0, n)
      this.buf = this.buf.slice(n)
      return out
    }, ms)
  }

  /** The line holding `re`, or null. What follows the line stays in the buffer. */
  line(re, ms) {
    return this.until(() => {
      const end = this.buf.lastIndexOf(10)
      if (end < 0) return null
      const lines = String.fromCharCode(...this.buf.subarray(0, end + 1)).split('\n')
      const hit = lines.find((l) => re.test(l))
      if (hit === undefined) return null
      this.buf = this.buf.slice(end + 1)
      return hit.trim()
    }, ms)
  }
}

/** Talk in lines to get going, and in lines at the end; packets in between. */
async function session(link, command, re, body) {
  const rx = new Rx(link.onBytes)
  return link.exclusive(rx.feed, async () => {
    rx.text = true
    link.write(encodeCommand(command), true)
    const ready = await rx.line(re, 5000)
    if (ready === null) throw new Error(`The board did not answer ${command.split(' ')[0]}.`)
    if (!ready.includes('READY')) throw new Error(ready)
    await sleep(100)
    rx.text = false
    rx.clear()
    const result = await body(rx, ready)
    rx.text = true
    return result
  })
}

async function endOf(rx, re, ms) {
  const end = await rx.line(re, ms)
  if (end === null) throw new Error('The board did not say how it went.')
  if (!end.includes('OK')) throw new Error(end)
  return end
}

/**
 * Replaces path on the card. A failed upload leaves any old copy alone.
 *
 * @param {any} link
 * @param {string} path
 * @param {Uint8Array} data
 * @param {(sent: number) => void} [onProgress]
 */
export function putFile(link, path, data, onProgress = () => {}) {
  const hex = crc32(data).toString(16).toUpperCase().padStart(8, '0')
  const re = /(?:FILE_WRITE (READY|OK|FAIL)|^FAIL )/
  return session(link, `FILE_WRITE ${path} ${data.length} ${hex} ${BAUD}`, re, async (rx) => {
    let next = 0
    let tries = 0
    while (next < data.length) {
      const head = u32(next)
      const body = data.subarray(next, next + PACKET)
      const summed = new Uint8Array(4 + body.length)
      summed.set(head)
      summed.set(body, 4)
      const packet = new Uint8Array(HEAD + body.length)
      packet.set(head)
      packet.set(u32(crc32(summed)), 4)
      packet.set(body, HEAD)
      rx.clear()
      link.write(packet, true)

      const ans = await rx.take(9, WAIT_MS)
      const off = ans && ans[0] === 0x41 ? readU32(ans, 1) : -1
      const good = off >= 0 && readU32(ans, 5) === (~off >>> 0) && off <= data.length
      if (good && off > next) {
        next = off
        tries = 0
        onProgress(next)
        continue
      }
      if (good) next = off
      if (++tries >= TRIES) throw new Error(`The board kept refusing the packet at ${next}.`)
    }
    rx.text = true
    await endOf(rx, re, 15000 + (data.length * 10 * 1000) / BAUD)
  })
}

/**
 * The file, whole and checked.
 *
 * @param {any} link
 * @param {string} path
 * @param {(got: number) => void} [onProgress]
 * @returns {Promise<Uint8Array>}
 */
export function getFile(link, path, onProgress = () => {}) {
  const re = /(?:FILE_READ (READY|OK|FAIL)|^FAIL )/
  return session(link, `FILE_READ ${path} ${BAUD}`, re, async (rx, ready) => {
    const data = new Uint8Array(Number(/READY (\d+)/.exec(ready)[1]))
    let next = 0
    let tries = 0
    while (next < data.length) {
      const req = new Uint8Array(9)
      req[0] = 0x52
      req.set(u32(next), 1)
      req.set(u32(~next), 5)
      rx.clear()
      link.write(req, true)

      const len = Math.min(PACKET, data.length - next)
      const packet = await rx.take(HEAD + len, WAIT_MS)
      if (packet && readU32(packet, 0) === next) {
        const summed = new Uint8Array(4 + len)
        summed.set(packet.subarray(0, 4))
        summed.set(packet.subarray(HEAD), 4)
        if (crc32(summed) === readU32(packet, 4)) {
          data.set(packet.subarray(HEAD), next)
          next += len
          tries = 0
          onProgress(next)
          continue
        }
      }
      if (++tries >= TRIES) throw new Error(`The board kept failing the packet at ${next}.`)
    }
    rx.text = true
    const end = await endOf(rx, re, 15000)
    if (crc32(data) !== parseInt(/OK ([0-9A-F]+)/.exec(end)[1], 16)) throw new Error('The file arrived damaged.')
    return data
  })
}
