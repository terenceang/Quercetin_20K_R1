/**
 * dotmatrix.ts - Epson ESC/P 8-Pin / 9-Pin Dot Matrix Graphics & Banner Emulator
 *
 * Implements:
 *  - Full 8-pin bit-image decoding:
 *      ESC K (60 DPI single density)
 *      ESC L / ESC Y (120 DPI double density)
 *      ESC Z (240 DPI quad density)
 *      ESC * (bit image modes 0..6)
 *  - Micro line spacing:
 *      ESC 3 n (n/216" - essential for zero-gap Print Shop banners!)
 *      ESC A n (n/72")
 *      ESC 0 (1/8"), ESC 1 (7/72"), ESC 2 (1/6" standard)
 *      ESC J n (n/216" immediate feed)
 *  - Text character dot rendering with authentic 5x7 matrix font
 *  - Bold double-strike, italics, underline, double-width (SO/DC4/ESC W)
 *  - Tractor-feed fanfold paper rendering:
 *      - Sprocket hole guide strips (left and right)
 *      - Perforated page fold tear lines (every 11 inches)
 *      - Green-bar alternating stripes or plain fanfold paper
 *  - Continuous horizontal or vertical scroll for Print Shop banners
 */

export interface DotMatrixOptions {
  paperStyle?: 'greenbar' | 'plain'
  inkColor?: string
  leftMarginUnits?: number
  topMarginUnits?: number
}

// 5x7 Dot-Matrix Font Table (ASCII 32 ' ' to 126 '~')
// Each glyph is 5 columns of 7 vertical dots (bits 0..6, bit 0 is top dot).
const FONT_5X7: Record<number, number[]> = {
  32: [0x00, 0x00, 0x00, 0x00, 0x00], // Space
  33: [0x00, 0x00, 0x5F, 0x00, 0x00], // !
  34: [0x00, 0x07, 0x00, 0x07, 0x00], // "
  35: [0x14, 0x7F, 0x14, 0x7F, 0x14], // #
  36: [0x24, 0x2A, 0x7F, 0x2A, 0x12], // $
  37: [0x23, 0x13, 0x08, 0x64, 0x62], // %
  38: [0x36, 0x49, 0x55, 0x22, 0x50], // &
  39: [0x00, 0x05, 0x03, 0x00, 0x00], // '
  40: [0x00, 0x1C, 0x22, 0x41, 0x00], // (
  41: [0x00, 0x41, 0x22, 0x1C, 0x00], // )
  42: [0x14, 0x08, 0x3E, 0x08, 0x14], // *
  43: [0x08, 0x08, 0x3E, 0x08, 0x08], // +
  44: [0x00, 0x50, 0x30, 0x00, 0x00], // ,
  45: [0x08, 0x08, 0x08, 0x08, 0x08], // -
  46: [0x00, 0x60, 0x60, 0x00, 0x00], // .
  47: [0x20, 0x10, 0x08, 0x04, 0x02], // /
  48: [0x3E, 0x51, 0x49, 0x45, 0x3E], // 0
  49: [0x00, 0x42, 0x7F, 0x40, 0x00], // 1
  50: [0x42, 0x61, 0x51, 0x49, 0x46], // 2
  51: [0x21, 0x41, 0x45, 0x4B, 0x31], // 3
  52: [0x18, 0x14, 0x12, 0x7F, 0x10], // 4
  53: [0x27, 0x45, 0x45, 0x45, 0x39], // 5
  54: [0x3C, 0x4A, 0x49, 0x49, 0x30], // 6
  55: [0x01, 0x71, 0x09, 0x05, 0x03], // 7
  56: [0x36, 0x49, 0x49, 0x49, 0x36], // 8
  57: [0x06, 0x49, 0x49, 0x29, 0x1E], // 9
  58: [0x00, 0x36, 0x36, 0x00, 0x00], // :
  59: [0x00, 0x56, 0x36, 0x00, 0x00], // ;
  60: [0x08, 0x14, 0x22, 0x41, 0x00], // <
  61: [0x14, 0x14, 0x14, 0x14, 0x14], // =
  62: [0x00, 0x41, 0x22, 0x14, 0x08], // >
  63: [0x02, 0x01, 0x51, 0x09, 0x06], // ?
  64: [0x32, 0x49, 0x79, 0x41, 0x3E], // @
  65: [0x7E, 0x11, 0x11, 0x11, 0x7E], // A
  66: [0x7F, 0x49, 0x49, 0x49, 0x36], // B
  67: [0x3E, 0x41, 0x41, 0x41, 0x22], // C
  68: [0x7F, 0x41, 0x41, 0x22, 0x1C], // D
  69: [0x7F, 0x49, 0x49, 0x49, 0x41], // E
  70: [0x7F, 0x09, 0x09, 0x09, 0x01], // F
  71: [0x3E, 0x41, 0x49, 0x49, 0x7A], // G
  72: [0x7F, 0x08, 0x08, 0x08, 0x7F], // H
  73: [0x00, 0x41, 0x7F, 0x41, 0x00], // I
  74: [0x20, 0x40, 0x41, 0x3F, 0x01], // J
  75: [0x7F, 0x08, 0x14, 0x22, 0x41], // K
  76: [0x7F, 0x40, 0x40, 0x40, 0x40], // L
  77: [0x7F, 0x02, 0x0C, 0x02, 0x7F], // M
  78: [0x7F, 0x04, 0x08, 0x10, 0x7F], // N
  79: [0x3E, 0x41, 0x41, 0x41, 0x3E], // O
  80: [0x7F, 0x09, 0x09, 0x09, 0x06], // P
  81: [0x3E, 0x41, 0x51, 0x21, 0x5E], // Q
  82: [0x7F, 0x09, 0x19, 0x29, 0x46], // R
  83: [0x46, 0x49, 0x49, 0x49, 0x31], // S
  84: [0x01, 0x01, 0x7F, 0x01, 0x01], // T
  85: [0x3F, 0x40, 0x40, 0x40, 0x3F], // U
  86: [0x1F, 0x20, 0x40, 0x20, 0x1F], // V
  87: [0x7F, 0x20, 0x18, 0x20, 0x7F], // W
  88: [0x63, 0x14, 0x08, 0x14, 0x63], // X
  89: [0x07, 0x08, 0x70, 0x08, 0x07], // Y
  90: [0x61, 0x51, 0x49, 0x45, 0x43], // Z
  91: [0x00, 0x7F, 0x41, 0x41, 0x00], // [
  92: [0x02, 0x04, 0x08, 0x10, 0x20], // \
  93: [0x00, 0x41, 0x41, 0x7F, 0x00], // ]
  94: [0x04, 0x02, 0x01, 0x02, 0x04], // ^
  95: [0x40, 0x40, 0x40, 0x40, 0x40], // _
  96: [0x00, 0x01, 0x02, 0x04, 0x00], // `
  97: [0x20, 0x54, 0x54, 0x54, 0x78], // a
  98: [0x7F, 0x48, 0x44, 0x44, 0x38], // b
  99: [0x38, 0x44, 0x44, 0x44, 0x20], // c
  100: [0x38, 0x44, 0x44, 0x48, 0x7F], // d
  101: [0x38, 0x54, 0x54, 0x54, 0x18], // e
  102: [0x08, 0x7E, 0x09, 0x01, 0x02], // f
  103: [0x0C, 0x52, 0x52, 0x52, 0x3E], // g
  104: [0x7F, 0x08, 0x04, 0x04, 0x78], // h
  105: [0x00, 0x44, 0x7D, 0x40, 0x00], // i
  106: [0x20, 0x40, 0x44, 0x3D, 0x00], // j
  107: [0x7F, 0x10, 0x28, 0x44, 0x00], // k
  108: [0x00, 0x41, 0x7F, 0x40, 0x00], // l
  109: [0x7C, 0x04, 0x18, 0x04, 0x78], // m
  110: [0x7C, 0x08, 0x04, 0x04, 0x78], // n
  111: [0x38, 0x44, 0x44, 0x44, 0x38], // o
  112: [0x7C, 0x14, 0x14, 0x14, 0x08], // p
  113: [0x08, 0x14, 0x14, 0x18, 0x7C], // q
  114: [0x7C, 0x08, 0x04, 0x04, 0x08], // r
  115: [0x48, 0x54, 0x54, 0x54, 0x20], // s
  116: [0x04, 0x3F, 0x44, 0x40, 0x20], // t
  117: [0x3C, 0x40, 0x40, 0x20, 0x7C], // u
  118: [0x1C, 0x20, 0x40, 0x20, 0x1C], // v
  119: [0x3C, 0x40, 0x30, 0x40, 0x3C], // w
  120: [0x44, 0x28, 0x10, 0x28, 0x44], // x
  121: [0x0C, 0x50, 0x50, 0x50, 0x3C], // y
  122: [0x44, 0x64, 0x54, 0x4C, 0x44], // z
  123: [0x00, 0x08, 0x36, 0x41, 0x00], // {
  124: [0x00, 0x00, 0x7F, 0x00, 0x00], // |
  125: [0x00, 0x41, 0x36, 0x08, 0x00], // }
  126: [0x08, 0x04, 0x08, 0x10, 0x08], // ~
}

/**
 * Checks if raw stream contains ESC/P bit-image graphics commands.
 */
export function hasDotMatrixGraphics(raw: string | Uint8Array): boolean {
  const bytes = typeof raw === 'string' ? binaryStringToBytes(raw) : raw
  const len = bytes.length
  for (let i = 0; i < len - 2; i++) {
    if (bytes[i] === 0x1b) {
      const cmd = bytes[i + 1]
      // ESC K, ESC L, ESC Y, ESC Z, ESC *
      if (cmd === 0x4b || cmd === 0x4c || cmd === 0x59 || cmd === 0x5a || cmd === 0x2a) {
        return true
      }
    }
  }
  return false
}

export function binaryStringToBytes(str: string): Uint8Array {
  const bytes = new Uint8Array(str.length)
  for (let i = 0; i < str.length; i++) {
    bytes[i] = str.charCodeAt(i) & 0xff
  }
  return bytes
}

export interface RenderResult {
  pages: number
  width: number
  height: number
  hasGraphics: boolean
  cursorY: number
}

/**
 * Renders the captured printer stream onto an HTML5 canvas replicating an Epson 9-pin
 * dot-matrix printer on tractor-feed fanfold continuous paper.
 */
export function renderDotMatrix(
  canvas: HTMLCanvasElement,
  raw: string | Uint8Array,
  options: DotMatrixOptions = {}
): RenderResult {
  const bytes = typeof raw === 'string' ? binaryStringToBytes(raw) : raw
  const len = bytes.length

  // Dimensions & Coordinate System:
  // Horizontal: 240 units / inch
  // Vertical: 216 units / inch
  // Tractor guide strips: 120 units each (0.5 inch left and right)
  // Printable area: 1920 units (8.0 inches)
  // Total canvas width: 2160 units (9.0 inches fanfold paper)
  const CANVAS_WIDTH = 2160
  const TRACTOR_WIDTH = 120
  const PAGE_HEIGHT_UNITS = 2376 // 11.0 inches * 216 units/inch

  const leftMargin = TRACTOR_WIDTH + (options.leftMarginUnits ?? 30) // ~1/8" inset
  const topMargin = options.topMarginUnits ?? 72 // ~1/3" top margin

  // First pass: scan to determine total height and page count
  let curY = topMargin
  let lineSpacing = 36 // default: 1/6" = 36/216"
  let maxY = curY + PAGE_HEIGHT_UNITS
  let foundGraphics = false

  let i = 0
  while (i < len) {
    const b = bytes[i++]
    if (b === 0x1b) {
      if (i >= len) break
      const cmd = bytes[i++]
      if (cmd === 0x40) {
        lineSpacing = 36
      } else if (cmd === 0x4b || cmd === 0x4c || cmd === 0x59 || cmd === 0x5a) {
        foundGraphics = true
        if (i + 1 >= len) break
        const n1 = bytes[i++]
        const n2 = bytes[i++]
        const cnt = n1 + n2 * 256
        i += Math.min(cnt, len - i)
        maxY = Math.max(maxY, curY + 24)
      } else if (cmd === 0x2a) {
        foundGraphics = true
        if (i + 2 >= len) break
        i++ // mode m
        const n1 = bytes[i++]
        const n2 = bytes[i++]
        const cnt = n1 + n2 * 256
        i += Math.min(cnt, len - i)
        maxY = Math.max(maxY, curY + 24)
      } else if (cmd === 0x33) {
        if (i < len) lineSpacing = bytes[i++]
      } else if (cmd === 0x41) {
        if (i < len) lineSpacing = bytes[i++] * 3
      } else if (cmd === 0x30) {
        lineSpacing = 27
      } else if (cmd === 0x31) {
        lineSpacing = 21
      } else if (cmd === 0x32) {
        lineSpacing = 36
      } else if (cmd === 0x4a) {
        if (i < len) {
          curY += bytes[i++]
          maxY = Math.max(maxY, curY + 24)
        }
      }
    } else if (b === 0x0a) {
      curY += lineSpacing
      maxY = Math.max(maxY, curY + 24)
    } else if (b === 0x0c) {
      curY = (Math.floor((curY - topMargin) / PAGE_HEIGHT_UNITS) + 1) * PAGE_HEIGHT_UNITS + topMargin
      maxY = Math.max(maxY, curY + PAGE_HEIGHT_UNITS)
    }
  }

  // Calculate total pages and final canvas height
  const pageCount = Math.max(1, Math.ceil((maxY - topMargin) / PAGE_HEIGHT_UNITS))
  const CANVAS_HEIGHT = pageCount * PAGE_HEIGHT_UNITS

  canvas.width = CANVAS_WIDTH
  canvas.height = CANVAS_HEIGHT

  const ctx = canvas.getContext('2d')
  if (!ctx) return { pages: pageCount, width: CANVAS_WIDTH, height: CANVAS_HEIGHT, hasGraphics: foundGraphics, cursorY: topMargin }

  // 1. Draw Tractor-Feed Paper Background
  const paperStyle = options.paperStyle || 'greenbar'
  if (paperStyle === 'greenbar') {
    // Green-Bar Paper: Alternating 0.5" (108 units) stripes
    const stripeHeight = 108
    for (let sy = 0; sy < CANVAS_HEIGHT; sy += stripeHeight) {
      const isGreen = Math.floor(sy / stripeHeight) % 2 === 1
      ctx.fillStyle = isGreen ? '#EEF6EE' : '#FFFFFF'
      ctx.fillRect(0, sy, CANVAS_WIDTH, stripeHeight)
    }
  } else {
    // Plain fanfold off-white
    ctx.fillStyle = '#FAF8F5'
    ctx.fillRect(0, 0, CANVAS_WIDTH, CANVAS_HEIGHT)
  }

  // 2. Draw Left and Right Perforation Lines and Sprocket Holes
  ctx.strokeStyle = '#D4D0C8'
  ctx.lineWidth = 2
  ctx.setLineDash([6, 6])

  // Left tractor perforation
  ctx.beginPath()
  ctx.moveTo(TRACTOR_WIDTH, 0)
  ctx.lineTo(TRACTOR_WIDTH, CANVAS_HEIGHT)
  ctx.stroke()

  // Right tractor perforation
  ctx.beginPath()
  ctx.moveTo(CANVAS_WIDTH - TRACTOR_WIDTH, 0)
  ctx.lineTo(CANVAS_WIDTH - TRACTOR_WIDTH, CANVAS_HEIGHT)
  ctx.stroke()
  ctx.setLineDash([])

  // Sprocket holes (spaced every 0.5" = 108 units)
  const holeRadius = 16 // ~3.5mm
  for (let hy = 54; hy < CANVAS_HEIGHT; hy += 108) {
    // Left hole
    ctx.fillStyle = '#1E1E22' // darker tray/platen beneath hole
    ctx.beginPath()
    ctx.arc(60, hy, holeRadius, 0, Math.PI * 2)
    ctx.fill()
    ctx.strokeStyle = '#B8B4AA'
    ctx.stroke()

    // Right hole
    ctx.beginPath()
    ctx.arc(CANVAS_WIDTH - 60, hy, holeRadius, 0, Math.PI * 2)
    ctx.fill()
    ctx.stroke()
  }

  // 3. Draw Page Fold Perforations & Watermarks
  for (let p = 1; p < pageCount; p++) {
    const py = p * PAGE_HEIGHT_UNITS
    ctx.strokeStyle = '#A8A49C'
    ctx.lineWidth = 2
    ctx.setLineDash([8, 6])
    ctx.beginPath()
    ctx.moveTo(0, py)
    ctx.lineTo(CANVAS_WIDTH, py)
    ctx.stroke()
    ctx.setLineDash([])

    // Perforation fold label
    ctx.fillStyle = '#949088'
    ctx.font = 'bold 20px monospace'
    ctx.fillText(`--- PAGE FOLD [Page ${p} / ${pageCount}] ---`, TRACTOR_WIDTH + 40, py - 10)
  }

  // 4. Dot Matrix Emulation Print Head State
  const inkColor = options.inkColor || '#181A20' // Classic typewriter/dot-matrix fabric ribbon ink
  ctx.fillStyle = inkColor

  let x = leftMargin
  let y = topMargin
  lineSpacing = 36
  let bold = false
  let italic = false
  let underline = false
  let doubleWidth = false
  let charWidth = 24 // 10 CPI default (240 / 10 = 24)

  const drawPin = (px: number, py: number) => {
    // Draw 3x3 dot with slight soft circular ink spread
    ctx.fillRect(px - 1, py - 1, 3, 3)
  }

  const drawChar = (ascii: number, cx: number, cy: number) => {
    const glyph = FONT_5X7[ascii] || FONT_5X7[63] // Fallback to '?'
    const scaleX = doubleWidth ? 3 : 2
    const scaleY = 3
    const xOffset = italic ? 2 : 0

    for (let col = 0; col < 5; col++) {
      const colData = glyph[col]
      const px = cx + col * scaleX + (italic ? (col > 2 ? xOffset : 0) : 0)
      for (let row = 0; row < 7; row++) {
        if ((colData & (1 << row)) !== 0) {
          const py = cy + row * scaleY
          drawPin(px, py)
          if (bold) {
            // Double-strike with 1 unit horizontal displacement
            drawPin(px + 1, py)
          }
        }
      }
    }

    if (underline) {
      const underY = cy + 7 * scaleY + 2
      for (let u = 0; u < charWidth; u += 2) {
        drawPin(cx + u, underY)
      }
    }
  }

  const drawBitImage = (dpi: number, cnt: number) => {
    const dx = 240 / dpi
    for (let col = 0; col < cnt && i < len; col++) {
      const pinByte = bytes[i++]
      const px = Math.round(x + col * dx)
      // 8 pins: Bit 7 is top pin, bit 0 is bottom pin
      for (let p = 0; p < 8; p++) {
        if ((pinByte & (1 << (7 - p))) !== 0) {
          drawPin(px, y + p * 3) // 3 units = 1/72" spacing
        }
      }
    }
    x += cnt * dx
  }

  // 5. Execute Print Byte Stream
  i = 0
  while (i < len) {
    const b = bytes[i++]
    if (b === 0x1b) {
      if (i >= len) break
      const cmd = bytes[i++]
      if (cmd === 0x40) {
        // ESC @ : Initialize / Reset
        bold = false
        italic = false
        underline = false
        doubleWidth = false
        lineSpacing = 36
        charWidth = 24
      } else if (cmd === 0x4b || cmd === 0x4c || cmd === 0x59 || cmd === 0x5a) {
        // ESC K (60 DPI), ESC L (120 DPI), ESC Y (120 DPI), ESC Z (240 DPI)
        if (i + 1 >= len) break
        const n1 = bytes[i++]
        const n2 = bytes[i++]
        const dpi = cmd === 0x4b ? 60 : cmd === 0x5a ? 240 : 120
        drawBitImage(dpi, n1 + n2 * 256)
      } else if (cmd === 0x2a) {
        // ESC * m n1 n2 (Bit image)
        if (i + 2 >= len) break
        const m = bytes[i++]
        const n1 = bytes[i++]
        const n2 = bytes[i++]
        const dpi = m === 0 ? 60 : m === 3 ? 240 : 120
        drawBitImage(dpi, n1 + n2 * 256)
      } else if (cmd === 0x33) {
        // ESC 3 n : n/216" line spacing
        if (i < len) lineSpacing = bytes[i++]
      } else if (cmd === 0x41) {
        // ESC A n : n/72" line spacing
        if (i < len) lineSpacing = bytes[i++] * 3
      } else if (cmd === 0x30) {
        lineSpacing = 27 // 1/8"
      } else if (cmd === 0x31) {
        lineSpacing = 21 // 7/72"
      } else if (cmd === 0x32) {
        lineSpacing = 36 // 1/6"
      } else if (cmd === 0x4a) {
        // ESC J n : immediate paper feed
        if (i < len) y += bytes[i++]
      } else if (cmd === 0x45) {
        bold = true
      } else if (cmd === 0x46) {
        bold = false
      } else if (cmd === 0x34) {
        italic = true
      } else if (cmd === 0x35) {
        italic = false
      } else if (cmd === 0x2d) {
        if (i < len) underline = bytes[i++] !== 0
      } else if (cmd === 0x57) {
        if (i < len) {
          doubleWidth = bytes[i++] !== 0
          charWidth = doubleWidth ? 48 : 24
        }
      } else if (cmd === 0x4d) {
        charWidth = 20 // Elite 12 CPI
      } else if (cmd === 0x50) {
        charWidth = 24 // Pica 10 CPI
      }
    } else if (b === 0x0e) {
      // SO : Double-width on
      doubleWidth = true
      charWidth = 48
    } else if (b === 0x14) {
      // DC4 : Double-width off
      doubleWidth = false
      charWidth = 24
    } else if (b === 0x0d) {
      // CR : Carriage Return
      x = leftMargin
    } else if (b === 0x0a) {
      // LF : Line Feed
      y += lineSpacing
      x = leftMargin
    } else if (b === 0x0c) {
      // FF : Form Feed
      y = (Math.floor((y - topMargin) / PAGE_HEIGHT_UNITS) + 1) * PAGE_HEIGHT_UNITS + topMargin
      x = leftMargin
    } else if (b === 0x09) {
      // TAB
      const tabStop = 24 * 8
      x = Math.floor((x - leftMargin + tabStop) / tabStop) * tabStop + leftMargin
    } else if (b === 0x08) {
      // BS : Backspace
      x = Math.max(leftMargin, x - charWidth)
    } else if (b >= 0x20 && b <= 0x7e) {
      // Printable ASCII character
      if (x + charWidth <= CANVAS_WIDTH - TRACTOR_WIDTH) {
        drawChar(b, x, y)
        x += charWidth
      }
    }
  }

  return {
    pages: pageCount,
    width: CANVAS_WIDTH,
    height: CANVAS_HEIGHT,
    hasGraphics: foundGraphics,
    cursorY: y,
  }
}

/**
 * Slices a continuous dot-matrix canvas into individual Letter-sized page canvases.
 * Crucial for clean, perfect multi-page printing to real printers or PDF export.
 */
export function sliceCanvasPages(source: HTMLCanvasElement, pageCount: number): HTMLCanvasElement[] {
  const pages: HTMLCanvasElement[] = []
  const PAGE_HEIGHT = 2376
  const width = source.width

  for (let p = 0; p < pageCount; p++) {
    const pageCanvas = document.createElement('canvas')
    pageCanvas.width = width
    pageCanvas.height = PAGE_HEIGHT
    const pctx = pageCanvas.getContext('2d')
    if (pctx) {
      pctx.drawImage(source, 0, p * PAGE_HEIGHT, width, PAGE_HEIGHT, 0, 0, width, PAGE_HEIGHT)
    }
    pages.push(pageCanvas)
  }

  return pages
}
