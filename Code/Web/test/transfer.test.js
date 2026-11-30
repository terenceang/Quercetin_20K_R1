// node --test test/transfer.test.js
// putFile and getFile against a fake board doing what fpga_serial.c does, on a link
// that damages packets, loses them, and loses answers.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { crc32 } from '../src/api.js'
import { getFile, putFile } from '../src/transfer.js'

const PACKET = 4096
const LINGER_MS = 2500
const enc = new TextEncoder()

function u32(n) {
  const b = new Uint8Array(4)
  new DataView(b.buffer).setUint32(0, n >>> 0, true)
  return b
}
const rd = (b, at) => new DataView(b.buffer, b.byteOffset, b.length).getUint32(at, true)
const join = (...parts) => {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0))
  let at = 0
  for (const p of parts) {
    out.set(p, at)
    at += p.length
  }
  return out
}

/** fault(bytes) returns what survives the wire, in either direction. */
function board(file, fault = (b) => b, failEnd = null) {
  const b = {
    file,
    onBytes: () => {},
    sent: 0,
    saved: null,
    exclusive: async (onBytes, fn) => {
      const was = b.onBytes
      b.onBytes = onBytes
      try {
        return await fn()
      } finally {
        b.onBytes = was
      }
    },
    say: (s) => setTimeout(() => b.onBytes(enc.encode(`${s}\r\n`)), 0),
    answer: (bytes) => {
      const left = fault(bytes)
      if (left.length) setTimeout(() => b.onBytes(left), 0)
    },
    put: null,
    // As the board does: it stays for a while in case the last packet needs sending again.
    finish: (s) => {
      clearTimeout(b.leaving)
      b.leaving = setTimeout(() => b.say(s), LINGER_MS)
    },
    write(bytes) {
      if (bytes[0] === 0x15) {
        const line = new TextDecoder().decode(bytes.subarray(1)).trim()
        const w = /^FILE_WRITE (.*) (\d+) ([0-9A-F]+) (\d+)$/.exec(line)
        if (w) {
          b.put = { len: Number(w[2]), got: new Uint8Array(0) }
          b.say('FILE_WRITE READY')
          return
        }
        b.say(`FILE_READ READY ${b.file.length}`)
        return
      }
      b.sent++
      const wire = fault(bytes)
      if (b.put) {
        const off = wire.length >= 8 ? rd(wire, 0) : -1
        const want = Math.min(PACKET, b.put.len - off)
        const body = wire.subarray(8)
        if (off >= 0 && off <= b.put.got.length && body.length === want && crc32(join(wire.subarray(0, 4), body)) === rd(wire, 4)) {
          if (off === b.put.got.length) b.put.got = join(b.put.got, body)
        }
        const n = b.put.got.length
        b.answer(join(Uint8Array.of(0x41), u32(n), u32(~n)))
        if (n >= b.put.len) {
          b.saved = b.put.got
          b.finish(failEnd ?? 'FILE_WRITE OK')
        }
        return
      }
      if (wire.length !== 9 || wire[0] !== 0x52 || rd(wire, 5) !== (~rd(wire, 1) >>> 0)) return
      const off = rd(wire, 1)
      const body = b.file.subarray(off, off + PACKET)
      b.answer(join(u32(off), u32(crc32(join(u32(off), body))), body))
      if (off + body.length >= b.file.length) b.finish(`FILE_READ OK ${crc32(b.file).toString(16).toUpperCase().padStart(8, '0')}`)
    },
  }
  return b
}

// Seeded, so a failure repeats.
function faults(every) {
  let n = 0
  return {
    flip: (b) => {
      if (++n % every) return b
      const c = b.slice()
      c[Math.min(c.length - 1, 100)] ^= 1
      return c
    },
    lose: (b) => (++n % every ? b : new Uint8Array(0)),
    short: (b) => (++n % every ? b : join(b.subarray(0, 4), b.subarray(Math.min(b.length, 36)))),
  }
}

const SIZE = 3 * PACKET + 123
const sample = (n) => Uint8Array.from({ length: n }, (_, i) => (i * 7 + (i >> 8)) & 0xff)
const NAMES = ['flip', 'lose', 'short']

for (const name of NAMES) {
  test(`upload survives ${name}`, { timeout: 60000 }, async () => {
    const data = sample(SIZE)
    const b = board(null, faults(3)[name])
    await putFile(b, '/x', data)
    assert.deepEqual(b.saved, data)
    assert.ok(b.sent > 4, 'something had to be sent again')
  })
  test(`download survives ${name}`, { timeout: 60000 }, async () => {
    const data = sample(SIZE)
    const b = board(data, faults(3)[name])
    assert.deepEqual(await getFile(b, '/x'), data)
    assert.ok(b.sent > 4, 'something had to be asked for again')
  })
}

for (const n of [0, 1, PACKET, PACKET + 1]) {
  test(`${n} bytes both ways`, { timeout: 30000 }, async () => {
    const data = sample(n)
    const up = board(null)
    if (n === 0) up.say = ((say) => (s) => {
      say(s)
      if (s.includes('READY')) setTimeout(() => say('FILE_WRITE OK'), 150)
    })(up.say)
    await putFile(up, '/x', data)
    if (n) assert.deepEqual(up.saved, data)
    const down = board(data)
    if (n === 0) down.say = ((say) => (s) => {
      say(s)
      if (s.includes('READY')) setTimeout(() => say('FILE_READ OK 00000000'), 150)
    })(down.say)
    assert.deepEqual(await getFile(down, '/x'), data)
  })
}

test('every packet bad: the upload says so', { timeout: 60000 }, async () => {
  const b = board(null, faults(1).flip)
  await assert.rejects(putFile(b, '/x', sample(SIZE)), /kept refusing/)
})

test('every packet bad: the download says so', { timeout: 60000 }, async () => {
  const b = board(sample(SIZE), faults(1).flip)
  await assert.rejects(getFile(b, '/x'), /kept failing/)
})

test("the board's own failure reaches the caller", { timeout: 30000 }, async () => {
  const b = board(null, (x) => x, 'FILE_WRITE FAIL the card does not read back the same')
  await assert.rejects(putFile(b, '/x', sample(10)), /read back/)
})
