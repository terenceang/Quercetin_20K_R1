import test from 'node:test'
import assert from 'node:assert/strict'
import { resolve, hostKey, REPEAT_DELAY_MS, REPEAT_INTERVAL_MS } from '../src/keymap.js'
import {
  PKT_LEADER_KEY,
  PKT_LEADER_SPECIAL,
  PKT_SPECIAL_GAMEPAD,
  PKT_SPECIAL_RESET,
  PKT_SPECIAL_KEYS_UP,
  PKT_SPECIAL_MOUSE,
  PKT_BTN_PB0,
  PKT_BTN_PB1,
  PKT_BTN_PB2,
  PKT_BTN_MASK,
  PKT_RESET_HELD,
  PKT_MOUSE_BTN_MASK,
  PKT_MOUSE_DELTA_MAX,
  PKT_PADDLE_CENTER,
  PADDLE_CENTER,
  encodeKey,
  encodeKeysUp,
  encodeReset,
  encodeGamepad,
  encodeMouse,
} from '../src/protocol.js'
import { mapGamepad, padNear, gamepadChanged } from '../src/gamepad.js'

test('keymap: Shift+G produces uppercase G, Ctrl+G produces BELL', () => {
  assert.equal(resolve('g', { shift: false }), 0x67)
  assert.equal(resolve('g', { shift: true }), 0x47)
  assert.equal(resolve('g', { ctrl: true }), 0x07)
})

test('keymap: Ctrl-punctuation codes match usb_host.c', () => {
  assert.equal(resolve('2', { ctrl: true }), 0x00)
  assert.equal(resolve('lbracket', { ctrl: true }), 0x1b)
  assert.equal(resolve('backslash', { ctrl: true }), 0x1c)
  assert.equal(resolve('rbracket', { ctrl: true }), 0x1d)
  assert.equal(resolve('6', { ctrl: true }), 0x1e)
  assert.equal(resolve('minus', { ctrl: true }), 0x1f)
})

test('keymap: Numpad, Reset aliases, and Meta keys map to Apple //e keys', () => {
  assert.equal(hostKey('Numpad0'), '0')
  assert.equal(hostKey('Numpad9'), '9')
  assert.equal(hostKey('NumpadEnter'), 'return')
  assert.equal(resolve(hostKey('NumpadAdd')), 0x2b)
  assert.equal(resolve(hostKey('NumpadMultiply')), 0x2a)
  assert.equal(hostKey('End'), 'reset')
  assert.equal(hostKey('Pause'), 'reset')
  assert.equal(hostKey('F12'), 'reset')
  assert.equal(hostKey('MetaLeft'), 'apple-o')
  assert.equal(hostKey('MetaRight'), 'apple-c')
  assert.equal(REPEAT_DELAY_MS, 500)
  assert.equal(REPEAT_INTERVAL_MS, 55)
})

test('protocol: packet encoding, SSOT constants, and mouse clamping', () => {
  assert.equal(PADDLE_CENTER, PKT_PADDLE_CENTER)
  assert.equal(PKT_BTN_PB0 | PKT_BTN_PB1 | PKT_BTN_PB2, PKT_BTN_MASK)
  assert.deepEqual([...encodeKey(0x41, PKT_BTN_PB0 | PKT_BTN_PB1)], [PKT_LEADER_KEY, 0x41, 0x03])
  assert.deepEqual([...encodeKeysUp()], [PKT_LEADER_SPECIAL, PKT_SPECIAL_KEYS_UP])
  assert.deepEqual([...encodeReset(true, PKT_BTN_PB0)], [PKT_LEADER_SPECIAL, PKT_SPECIAL_RESET, PKT_RESET_HELD | 0x01])
  assert.deepEqual([...encodeGamepad(PKT_BTN_MASK, -5, 300)], [PKT_LEADER_SPECIAL, PKT_SPECIAL_GAMEPAD, PKT_BTN_MASK, 0, 255])
  assert.deepEqual([...encodeMouse(0xff, 200, -200)], [PKT_LEADER_SPECIAL, PKT_SPECIAL_MOUSE, PKT_MOUSE_BTN_MASK, PKT_MOUSE_DELTA_MAX, (-PKT_MOUSE_DELTA_MAX) & 0xff])
})

test('gamepad: mapGamepad supports stick deadzone, D-pad, and PB0..PB2', () => {
  const btns = (indices) =>
    Array.from({ length: 16 }, (_, i) => ({ pressed: indices.includes(i) }))
  // Deadzone keeps minor drift centred
  assert.deepEqual(mapGamepad({ id: 'Pad (USB)', axes: [0.05, -0.05], buttons: btns([]) }), {
    id: 'Pad',
    buttons: 0,
    pdl0: PADDLE_CENTER,
    pdl1: PADDLE_CENTER,
  })
  // D-pad overrides axes; buttons 0/1/2 map to PB0/PB1/PB2
  assert.deepEqual(mapGamepad({ id: 'Pad', axes: [0, 0], buttons: btns([0, 2, 12, 14]) }), {
    id: 'Pad',
    buttons: PKT_BTN_PB0 | PKT_BTN_PB2,
    pdl0: 0,
    pdl1: 0,
  })
  assert.deepEqual(mapGamepad({ id: 'Pad', axes: [0, 0], buttons: btns([1, 13, 15]) }), {
    id: 'Pad',
    buttons: PKT_BTN_PB1,
    pdl0: 255,
    pdl1: 255,
  })
})

test('gamepad: padNear hysteresis snaps endpoints and centre', () => {
  assert.equal(padNear(100, 102), true)
  assert.equal(padNear(100, 103), false)
  assert.equal(padNear(0, 1), false)
  assert.equal(padNear(255, 254), false)
  assert.equal(padNear(128, 127), false)
  assert.equal(gamepadChanged({ buttons: 0, pdl0: 102, pdl1: 128 }, { buttons: 0, pdl0: 100, pdl1: 128 }), false)
  assert.equal(gamepadChanged({ buttons: 1, pdl0: 100, pdl1: 128 }, { buttons: 0, pdl0: 100, pdl1: 128 }), true)
})
