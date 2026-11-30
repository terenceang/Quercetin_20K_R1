import { test } from 'node:test'
import assert from 'node:assert/strict'
import { hasCard, drivesIn, CARD_BIT } from '../src/cards.js'

test('core profile (Disk II only, card_mask 0x08) hides slot 7 and the SSC', () => {
  assert.equal(hasCard(0x08, 'disk2'), true)
  assert.equal(hasCard(0x08, 'prodos_hd'), false)
  assert.equal(hasCard(0x08, 'ssc'), false)
  assert.deepEqual(drivesIn(0x08), [0, 1])
})

test('default profile (0x1F) shows both disk cards', () => {
  assert.deepEqual(drivesIn(0x1f), [0, 1, 2, 3])
})

test('unknown mask shows everything', () => {
  assert.equal(hasCard(null, 'mouse'), true)
  assert.deepEqual(drivesIn(undefined), [0, 1, 2, 3])
})

test('bit order matches Tools/apply_profile.py CARD_MASK_BITS', () => {
  assert.deepEqual(Object.keys(CARD_BIT),
    ['ssc', 'mockingboard', 'softcard', 'disk2', 'prodos_hd', 'diag', 'mouse', 'thunderclock', 'grappler'])
})
