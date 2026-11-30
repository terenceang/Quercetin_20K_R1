import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  hasDotMatrixGraphics,
  binaryStringToBytes,
  renderDotMatrix,
  sliceCanvasPages,
} from '../src/dotmatrix.ts'

test('hasDotMatrixGraphics detects ESC/P bit-image commands', () => {
  // Pure text
  assert.equal(hasDotMatrixGraphics('10 PRINT "HELLO WORLD"'), false)
  assert.equal(hasDotMatrixGraphics('\x1bEBold\x1bF'), false)

  // ESC K: Single density bit image
  assert.equal(hasDotMatrixGraphics('\x1bK\x04\x00\xff\xaa\x55\x00'), true)

  // ESC L: Double density bit image
  assert.equal(hasDotMatrixGraphics('\x1bL\x02\x00\xaa\x55'), true)

  // ESC *: Bit image graphics
  assert.equal(hasDotMatrixGraphics('\x1b*\x00\x02\x00\xaa\x55'), true)
})

test('binaryStringToBytes preserves 8-bit graphics values', () => {
  const binary = '\x00\x1b\x4b\x80\xff'
  const bytes = binaryStringToBytes(binary)
  assert.equal(bytes.length, 5)
  assert.equal(bytes[0], 0x00)
  assert.equal(bytes[1], 0x1b)
  assert.equal(bytes[2], 0x4b)
  assert.equal(bytes[3], 0x80)
  assert.equal(bytes[4], 0xff)
})

test('renderDotMatrix parses ESC/P commands and calculates banner geometry', () => {
  // Mock canvas object for headless Node environment
  const mockCanvas = {
    width: 0,
    height: 0,
    getContext: () => ({
      fillStyle: '',
      strokeStyle: '',
      lineWidth: 0,
      setLineDash: () => {},
      fillRect: () => {},
      beginPath: () => {},
      moveTo: () => {},
      lineTo: () => {},
      stroke: () => {},
      arc: () => {},
      fill: () => {},
      fillText: () => {},
    }),
  }

  // Simulate The Print Shop banner:
  // 1. ESC 3 \x18 (24/216" line spacing = 8 pins zero-gap)
  // 2. ESC K \x02 \x00 \xFF \xFF (2 columns of all 8 pins)
  // 3. \r \n (advance line)
  const printShopData = '\x1b3\x18\x1bK\x02\x00\xff\xff\r\n\x1bK\x02\x00\xff\xff\r\n'
  const res = renderDotMatrix(mockCanvas, printShopData)

  assert.equal(res.hasGraphics, true)
  assert.ok(res.pages >= 1)
  assert.equal(res.width, 2160) // 9.0" tractor paper width
  assert.ok(mockCanvas.height >= 2376) // At least 1 full 11" fanfold page
})

test('renderDotMatrix handles Form Feed pagination', () => {
  const mockCanvas = {
    width: 0,
    height: 0,
    getContext: () => ({
      fillStyle: '',
      strokeStyle: '',
      lineWidth: 0,
      setLineDash: () => {},
      fillRect: () => {},
      beginPath: () => {},
      moveTo: () => {},
      lineTo: () => {},
      stroke: () => {},
      arc: () => {},
      fill: () => {},
      fillText: () => {},
    }),
  }

  const multiPageData = 'Page 1 text\r\n\x0cPage 2 text\r\n\x0cPage 3 text\r\n'
  const res = renderDotMatrix(mockCanvas, multiPageData)

  assert.equal(res.pages, 3)
  assert.equal(mockCanvas.height, 3 * 2376) // Exactly 3 fanfold pages
})
