// ============================================================================
//  splashArt.ts -- the Apple //e boot splash artwork.
//
//  The board stores 160 rows of 40 bytes in y order (/spiffs/splash.hgr): one
//  hi-res byte holds seven pixels, bit 0 leftmost.  This module paints that for
//  the preview and encodes a PNG/JPEG or a raw .hgr dump for upload.
// ============================================================================

import QRCode from 'qrcode'

export const SPLASH_W = 280
export const SPLASH_H = 160
export const SPLASH_ROW_BYTES = 40
export const SPLASH_BYTES = SPLASH_ROW_BYTES * SPLASH_H

export interface SplashOverlayInfo {
  profile?: string
  slots?: Record<string, string>
  clock?: string
  clockLabel?: string
  ip?: string
  wifiConnected?: boolean
  ntpSynced?: boolean
  diskReady?: boolean
  version?: string
}

const SPLASH_CACHE_KEY = 'q2e_splash_cache_v1'
let memSplashCache: Uint8Array | null = null

export function getCachedSplashBytes(): Uint8Array | null {
  if (memSplashCache) return memSplashCache
  try {
    const b64 = localStorage.getItem(SPLASH_CACHE_KEY)
    if (!b64) return null
    const bin = atob(b64)
    const bytes = new Uint8Array(bin.length)
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i)
    memSplashCache = bytes
    return bytes
  } catch {
    return null
  }
}

export function setCachedSplashBytes(bytes: Uint8Array): void {
  memSplashCache = bytes
  try {
    let bin = ''
    const chunk = 0x8000
    for (let i = 0; i < bytes.length; i += chunk) {
      bin += String.fromCharCode(...bytes.subarray(i, i + chunk))
    }
    localStorage.setItem(SPLASH_CACHE_KEY, btoa(bin))
  } catch {
    // Ignore storage quota errors; in-memory cache still holds it.
  }
}

export function clearCachedSplashBytes(): void {
  memSplashCache = null
  try {
    localStorage.removeItem(SPLASH_CACHE_KEY)
  } catch {
    // ignore
  }
}

/** The four hi-res artifact colours: column phase (even/odd) x the byte's high bit. */
const HGR = {
  violet: [255, 68, 253],
  green: [20, 245, 60],
  blue: [20, 207, 254],
  orange: [255, 106, 60],
} as const

/** Byte offset of scanline y in a standard 8 KB hi-res dump ($2000-$3FFF). */
function hgrScanlineOffset(y: number) {
  const textRow = Math.floor(y / 8)
  const rowOffset = (textRow & 7) * 128 + Math.floor(textRow / 8) * 40
  return (y % 8) * 0x400 + rowOffset
}

/** Accept the board's 6400-byte layout, or a standard 8192-byte HGR dump (first 160 lines). */
export function normaliseSplash(bytes: Uint8Array): Uint8Array {
  if (bytes.length === SPLASH_BYTES) return bytes
  if (bytes.length === 8192) {
    const out = new Uint8Array(SPLASH_BYTES)
    for (let y = 0; y < SPLASH_H; y++) {
      const src = hgrScanlineOffset(y)
      out.set(bytes.subarray(src, src + SPLASH_ROW_BYTES), y * SPLASH_ROW_BYTES)
    }
    return out
  }
  throw new Error(`expected a ${SPLASH_BYTES}-byte splash or an 8192-byte HGR dump, got ${bytes.length} bytes`)
}

function drawBootDot(ctx: CanvasRenderingContext2D, cx: number, cy: number, r: number, color: string) {
  ctx.beginPath()
  ctx.arc(cx, cy, r, 0, Math.PI * 2)
  ctx.fillStyle = color
  ctx.fill()
}

/** Reconstruct the dynamic boot status, slots 1-7, clock, QR zone, and footer on the 720x480 framebuffer. */
function drawBootOverlay(ctx: CanvasRenderingContext2D, w: number, h: number, overlay: SplashOverlayInfo) {
  const labelX = 48
  const statusY = 175
  const noteY = 200
  const slotY0 = 236
  const slotDy = 24
  const footY = 444
  const qrX = 500
  const qrY = 180
  const qrBox = 174
  const ipY = 368

  // Clear dynamic region below the rainbow bar in case of re-draw
  ctx.fillStyle = '#000000'
  ctx.fillRect(0, 168, w, h - 168)

  ctx.textBaseline = 'top'
  ctx.font = 'bold 15px "JetBrains Mono", "Fira Code", ui-monospace, monospace'

  // 1. Status row: DISK, WI-FI, NTP
  ctx.fillStyle = '#ffffff'
  ctx.fillText('DISK', labelX, statusY)
  drawBootDot(ctx, labelX + 66, statusY + 8, 5, overlay.diskReady === false ? '#ebcb8b' : '#14f53c')

  ctx.fillStyle = '#ffffff'
  ctx.fillText('WI-FI', 146, statusY)
  drawBootDot(ctx, 146 + 80, statusY + 8, 5, overlay.wifiConnected ? '#14f53c' : '#ebcb8b')

  ctx.fillStyle = '#ffffff'
  ctx.fillText('NTP', 260, statusY)
  drawBootDot(ctx, 260 + 52, statusY + 8, 5, overlay.ntpSynced ? '#14f53c' : '#ebcb8b')

  // 2. Status note
  ctx.fillStyle = '#9aa0a6'
  ctx.font = '14px "JetBrains Mono", "Fira Code", ui-monospace, monospace'
  const note = overlay.ip ? `HTTP://${overlay.ip}/` : 'BOOT SPLASH PREVIEW'
  ctx.fillText(note, labelX, noteY)

  // 3. Slots 1..7
  ctx.font = 'bold 15px "JetBrains Mono", "Fira Code", ui-monospace, monospace'
  for (let s = 1; s <= 7; s++) {
    const y = slotY0 + (s - 1) * slotDy
    const raw = overlay.slots?.[String(s)] ?? '—'
    const lower = raw.toLowerCase()
    const pop = raw !== '—' && !lower.includes('empty') && !lower.includes('none')
    drawBootDot(ctx, labelX + 6, y + 8, 3.5, pop ? '#14f53c' : '#4a4a4a')
    ctx.fillStyle = pop ? '#ffffff' : '#7a7a7a'
    ctx.fillText(`S${s}: ${raw.toUpperCase()}`, labelX + 20, y)
  }

  // 4. Clock line (row 8)
  const clkY = slotY0 + 7 * slotDy
  const clkActive = Boolean(overlay.clock && overlay.clock !== 'none')
  const clkText = (overlay.clockLabel || overlay.clock || '(NO CLOCK)').toUpperCase()
  drawBootDot(ctx, labelX + 6, clkY + 8, 3.5, clkActive ? '#14f53c' : '#4a4a4a')
  ctx.fillStyle = clkActive ? '#ffffff' : '#7a7a7a'
  ctx.fillText(`CK: ${clkText}`, labelX + 20, clkY)

  // 5. QR code on the right (matching fb_qr_box in a2_disk.c)
  const payload = overlay.ip ? `http://${overlay.ip}/` : ''
  if (payload) {
    const qr = QRCode.create(payload, { errorCorrectionLevel: 'M' })
    const n = qr.modules.size
    const m = Math.max(1, Math.floor(qrBox / (n + 4)))
    const total = m * (n + 4)
    const x0 = qrX + Math.floor((qrBox - total) / 2)
    const y0 = qrY + Math.floor((qrBox - total) / 2)
    ctx.fillStyle = '#ffffff'
    ctx.fillRect(x0, y0, total, total)
    ctx.fillStyle = '#000000'
    for (let my = 0; my < n; my++) {
      for (let mx = 0; mx < n; mx++) {
        if (qr.modules.get(my, mx)) {
          ctx.fillRect(x0 + m * (mx + 2), y0 + m * (my + 2), m, m)
        }
      }
    }
  } else {
    ctx.fillStyle = '#ffffff'
    ctx.fillRect(qrX, qrY, qrBox, qrBox)
  }
  ctx.font = 'bold 14px "JetBrains Mono", "Fira Code", ui-monospace, monospace'
  ctx.textAlign = 'center'
  if (overlay.ip) {
    ctx.fillStyle = '#ffffff'
    ctx.fillText(overlay.ip, qrX + qrBox / 2, ipY)
  }
  ctx.textAlign = 'left'

  // 6. Footer
  ctx.font = 'bold 14px "JetBrains Mono", "Fira Code", ui-monospace, monospace'
  ctx.fillStyle = '#888888'
  const prof = (overlay.profile || 'DEFAULT').toUpperCase()
  const ver = overlay.version ? `${overlay.version.toUpperCase()} ` : ''
  ctx.fillText(`${ver}${prof}`, labelX, footY)
}

/** Paint the artwork: "QFB1" 720x480 paletted RLE, or legacy 280x160 HGR. */
export function drawSplash(canvas: HTMLCanvasElement, bytes: Uint8Array, overlay?: SplashOverlayInfo) {
  if (
    bytes.length >= 8 + 96 &&
    bytes[0] === 0x51 &&
    bytes[1] === 0x46 &&
    bytes[2] === 0x42 &&
    bytes[3] === 0x31
  ) {
    const w = bytes[4] | (bytes[5] << 8)
    const h = bytes[6] | (bytes[7] << 8)
    canvas.width = w
    canvas.height = h
    const ctx = canvas.getContext('2d')
    if (!ctx) return
    const img = ctx.createImageData(w, h)
    const px = img.data
    const palOff = 8
    const rleOff = 8 + 32 * 3
    let o = 0
    const maxPx = w * h
    for (let i = rleOff; i + 1 < bytes.length && o < maxPx; i += 2) {
      const n = bytes[i]
      const ci = (bytes[i + 1] & 31) * 3
      const r = bytes[palOff + ci]
      const g = bytes[palOff + ci + 1]
      const b = bytes[palOff + ci + 2]
      const end = Math.min(o + n, maxPx)
      while (o < end) {
        const p = o * 4
        px[p] = r
        px[p + 1] = g
        px[p + 2] = b
        px[p + 3] = 255
        o++
      }
    }
    ctx.putImageData(img, 0, 0)
    if (overlay) drawBootOverlay(ctx, w, h, overlay)
    return
  }

  canvas.width = SPLASH_W
  canvas.height = SPLASH_H
  const ctx = canvas.getContext('2d')
  if (!ctx || bytes.length < SPLASH_BYTES) return

  const img = ctx.createImageData(SPLASH_W, SPLASH_H)
  const px = img.data
  for (let y = 0; y < SPLASH_H; y++) {
    for (let b = 0; b < SPLASH_ROW_BYTES; b++) {
      const v = bytes[y * SPLASH_ROW_BYTES + b]
      const high = (v & 0x80) !== 0
      for (let bit = 0; bit < 7; bit++) {
        const x = b * 7 + bit
        const on = (v >> bit) & 1
        let c: readonly number[] = [0, 0, 0]
        if (on) {
          const even = (x & 1) === 0
          c = high ? (even ? HGR.blue : HGR.orange) : (even ? HGR.violet : HGR.green)
        }
        const o = (y * SPLASH_W + x) * 4
        px[o] = c[0]
        px[o + 1] = c[1]
        px[o + 2] = c[2]
        px[o + 3] = 255
      }
    }
  }
  ctx.putImageData(img, 0, 0)
}

/** Encode an image file: fit it on black, then choose, per 7-pixel group, the
 *  high bit whose two artifact colours fit the picture best. */
export async function imageToSplash(file: File): Promise<Uint8Array> {
  const bmp = await createImageBitmap(file)
  const canvas = document.createElement('canvas')
  canvas.width = SPLASH_W
  canvas.height = SPLASH_H
  const ctx = canvas.getContext('2d', { willReadFrequently: true })
  if (!ctx) throw new Error('no 2D canvas')

  ctx.fillStyle = '#000'
  ctx.fillRect(0, 0, SPLASH_W, SPLASH_H)
  const scale = Math.min(SPLASH_W / bmp.width, SPLASH_H / bmp.height)
  const w = Math.max(1, Math.round(bmp.width * scale))
  const h = Math.max(1, Math.round(bmp.height * scale))
  ctx.imageSmoothingQuality = 'high'
  ctx.drawImage(bmp, Math.round((SPLASH_W - w) / 2), Math.round((SPLASH_H - h) / 2), w, h)
  bmp.close()

  const src = ctx.getImageData(0, 0, SPLASH_W, SPLASH_H).data
  const out = new Uint8Array(SPLASH_BYTES)

  for (let y = 0; y < SPLASH_H; y++) {
    for (let b = 0; b < SPLASH_ROW_BYTES; b++) {
      let best = 0
      let bestErr = Infinity
      for (let high = 0; high < 2; high++) {
        let bits = 0
        let err = 0
        for (let bit = 0; bit < 7; bit++) {
          const x = b * 7 + bit
          const o = (y * SPLASH_W + x) * 4
          const r = src[o], g = src[o + 1], bl = src[o + 2]
          const even = (x & 1) === 0
          const c = high ? (even ? HGR.blue : HGR.orange) : (even ? HGR.violet : HGR.green)
          const dOn = (r - c[0]) ** 2 + (g - c[1]) ** 2 + (bl - c[2]) ** 2
          const dOff = r * r + g * g + bl * bl
          if (dOn < dOff) {
            bits |= 1 << bit
            err += dOn
          } else {
            err += dOff
          }
        }
        if (err < bestErr) {
          bestErr = err
          best = bits | (high ? 0x80 : 0)
        }
      }
      out[y * SPLASH_ROW_BYTES + b] = best
    }
  }
  return out
}
