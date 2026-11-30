import test from 'node:test'
import assert from 'node:assert/strict'
import { AppleStream } from '../src/stream.js'

test('stream parses printer data byte following 0x1C marker', () => {
  const stream = new AppleStream()
  const out = stream.push([0x1c, 0x48, 0x1c, 0x69]) // 'H', 'i'
  assert.equal(out.events.length, 2)
  assert.deepEqual(out.events[0], { t: 'prn', b: 0x48 })
  assert.deepEqual(out.events[1], { t: 'prn', b: 0x69 })
})

test('stream does not treat normal bytes as printer data', () => {
  const stream = new AppleStream()
  const out = stream.push([0x48, 0x65, 0x6c, 0x6c, 0x6f, 0x0d])
  assert.equal(out.events.length, 0)
  assert.deepEqual(out.text, ['Hello'])
})
