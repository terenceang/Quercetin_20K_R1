import JSZip from 'jszip'
import { crc32Hex } from './crc32'

export interface ManifestRom {
  file: string
  size: number
  crc32: string
  what: string
  sources: string[]
}

export interface BundleManifest {
  format: string
  profile: string
  description: string
  base?: string
  custom?: boolean
  debugger?: boolean
  rom_set?: string
  git_commit?: string
  build_date?: string
  slots?: Record<string, string>
  drives?: Record<string, string>
  files?: Record<string, { size: number; crc32: string }>
  roms?: ManifestRom[]
}

export interface ParsedBitstream {
  device: string
  checksumHex: string
  data: Uint8Array
}

export interface ParsedBundle {
  fileName: string
  manifest: BundleManifest
  firmwareMerged: Uint8Array
  firmwareApp?: Uint8Array
  bitstream: ParsedBitstream
}

export interface RomCheckItem {
  rom: ManifestRom
  status: 'ok' | 'missing' | 'error'
  detail: string
  data?: Uint8Array
}

export function parseGowinFs(fsText: string): ParsedBitstream {
  const lines = fsText.split(/\r?\n/)
  const devLine = lines.find((l) => l.startsWith('//Device:'))
  const device = devLine ? devLine.split(':', 2)[1].trim() : '?'
  if (device !== 'GW2A-18') {
    throw new Error(`Bitstream is for ${device}, not the Rev 1 GW2A-18`)
  }

  const csumLine = lines.find((l) => l.startsWith('//CheckSum:'))
  if (!csumLine) {
    throw new Error('Bitstream is missing //CheckSum header')
  }
  const csumVal = parseInt(csumLine.split(':', 2)[1].trim(), 16)
  const checksumHex = csumVal.toString(16).toUpperCase().padStart(4, '0')

  const bitChunks: string[] = []
  let totalBits = 0
  for (const raw of lines) {
    const line = raw.trim()
    if (!line || line.startsWith('//')) continue
    bitChunks.push(line)
    totalBits += line.length
  }

  if (totalBits === 0 || totalBits % 8 !== 0) {
    throw new Error('Corrupt .fs bitstream: invalid bit length')
  }

  const data = new Uint8Array(totalBits / 8)
  let bitIdx = 0
  for (const chunk of bitChunks) {
    for (let i = 0; i < chunk.length; i++) {
      const ch = chunk.charCodeAt(i)
      if (ch !== 48 && ch !== 49) {
        throw new Error('Corrupt .fs bitstream: non-binary character')
      }
      if (ch === 49) {
        data[bitIdx >> 3] |= 1 << (7 - (bitIdx & 7))
      }
      bitIdx++
    }
  }

  return { device, checksumHex, data }
}

export async function parseBundleZip(file: File): Promise<ParsedBundle> {
  const zip = await JSZip.loadAsync(await file.arrayBuffer())
  const manifestEntry = zip.file('manifest.json')
  if (!manifestEntry) {
    throw new Error('Corrupt bundle: missing manifest.json')
  }

  const manifest: BundleManifest = JSON.parse(await manifestEntry.async('string'))
  const filesMap = manifest.files
  if (!filesMap || typeof filesMap !== 'object') {
    throw new Error('Corrupt bundle: manifest.json is missing files checksums')
  }
  const extracted = new Map<string, Uint8Array>()

  for (const [fname, finfo] of Object.entries(filesMap)) {
    if (!finfo || typeof finfo.crc32 !== 'string' || !finfo.crc32) {
      throw new Error(`Corrupt bundle: missing CRC32 for '${fname}' in manifest.json`)
    }
    const entry = zip.file(fname)
    if (!entry) {
      throw new Error(`Missing file '${fname}' in bundle archive`)
    }
    const bytes = await entry.async('uint8array')
    const actualCrc = crc32Hex(bytes)
    if (actualCrc !== finfo.crc32.toUpperCase()) {
      throw new Error(`Integrity check failed for '${fname}' (CRC ${actualCrc} != ${finfo.crc32})`)
    }
    extracted.set(fname, bytes)
  }

  const fwBytes = extracted.get('firmware_merged.bin')
  const appBytes = extracted.get('firmware_app.bin')
  const fsBytes = extracted.get('fpga.fs')
  if (!fwBytes || !fsBytes) {
    throw new Error('Corrupt bundle: manifest.json must include CRC32 entries for firmware_merged.bin and fpga.fs')
  }

  const fsText = new TextDecoder().decode(fsBytes)
  const bitstream = parseGowinFs(fsText)

  return {
    fileName: file.name,
    manifest,
    firmwareMerged: fwBytes,
    firmwareApp: appBytes,
    bitstream,
  }
}

export async function checkRomsAgainstManifest(
  manifest: BundleManifest,
  userFiles: Map<string, File>,
): Promise<RomCheckItem[]> {
  const reqs = manifest.roms ?? []
  const items: RomCheckItem[] = []

  // Case-insensitive lookup by basename
  const byLowerName = new Map<string, File>()
  for (const [name, f] of userFiles.entries()) {
    byLowerName.set(name.toLowerCase(), f)
  }

  for (const rom of reqs) {
    const parts: Uint8Array[] = []
    let missingName: string | null = null

    for (const spec of rom.sources) {
      let name = spec
      let start = -1
      let end = -1
      if (spec.includes('@')) {
        const idx = spec.lastIndexOf('@')
        name = spec.slice(0, idx)
        const [a, b] = spec.slice(idx + 1).split('-')
        start = parseInt(a, 16)
        end = parseInt(b, 16)
      }
      const f = byLowerName.get(name.toLowerCase())
      if (!f) {
        missingName = name
        break
      }
      const raw = new Uint8Array(await f.arrayBuffer())
      parts.push(start >= 0 ? raw.slice(start, end + 1) : raw)
    }

    if (missingName) {
      items.push({
        rom,
        status: 'missing',
        detail: `Missing '${missingName}'`,
      })
      continue
    }

    const totalLen = parts.reduce((acc, p) => acc + p.length, 0)
    const combined = new Uint8Array(totalLen)
    let offset = 0
    for (const p of parts) {
      combined.set(p, offset)
      offset += p.length
    }

    const crc = crc32Hex(combined)
    if (combined.length !== rom.size || crc !== rom.crc32.toUpperCase()) {
      items.push({
        rom,
        status: 'error',
        detail: `Got ${combined.length} B (CRC ${crc}), expected ${rom.size} B (CRC ${rom.crc32})`,
      })
      continue
    }

    items.push({
      rom,
      status: 'ok',
      detail: `${combined.length} bytes · CRC ${crc}`,
      data: combined,
    })
  }

  return items
}
