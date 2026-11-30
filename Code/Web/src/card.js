// ============================================================================
//  card.js -- what a listed image is, and what to store for an uploaded one.
//
//  The board owns the card: it lists /sdcard/Disks and mounts by path over
//  /api/disks.  This module only decides whether a file suits a drive, describes
//  it, and converts an upload to the form the board wants.
// ============================================================================

import { from83 } from './fat32.js'
import { DISK_BYTES, HD_BLOCK_BYTES, HD_MAX_BLOCKS, validateHardDiskImage } from './disk.js'
import { toWoz, WOZ_MAX } from './woz.js'

const ext = (name) => (/\.([^.]*)$/.exec(name)?.[1] ?? '').toLowerCase()

/**
 * Whether drive `d` (0-3: S6D1 S6D2 S7D1 S7D2) can use `file`, by the same
 * rules a2_disk_mount enforces on the board: slot 6 takes a WOZ bitstream up
 * to 1 MB (a .dsk/.do/.nib, or exactly 140 KB of .po, is a floppy order the
 * page converts to WOZ on upload, src/woz.js), slot 7 a .hdv/.po/.2mg of
 * whole 512-byte blocks up to 65,535 of them.  Extension alone is not
 * enough: an 800 KB .po is a slot 7 volume, not a floppy.
 *
 * @param {{ name: string, short: string, size: number }} file
 * @param {number} d
 */
export function fitsDrive(file, d) {
  const e = ext(file.name || from83(file.short || ''))
  const size = file.size ?? 0
  if (d < 2) {
    if (e === 'po') return size === DISK_BYTES // only the 140 KB .po is a floppy
    if (e === 'woz') return size > 0 && size <= WOZ_MAX
    return ['dsk', 'do', 'nib'].includes(e)
  }
  if (e === '2mg') {
    return size >= 64 + HD_BLOCK_BYTES && size <= 64 + HD_MAX_BLOCKS * HD_BLOCK_BYTES + 65536
  }
  return (
    ['hdv', 'po'].includes(e) &&
    size > 0 &&
    size % HD_BLOCK_BYTES === 0 &&
    size <= HD_MAX_BLOCKS * HD_BLOCK_BYTES
  )
}

/**
 * Format human-readable tooltip details for a card file.
 * Includes disk name, FAT 8.3 name, exact size, type, format (e.g. WOZ 1, WOZ 2, HDV),
 * mount status, and fragmentation status if fragmented.
 *
 * @param {{ name: string, short: string, size: number, wozVersion?: number, fragmented?: boolean }} file
 * @param {string[]} [mountedIn] Array of drive labels where mounted (e.g. ['S6,D1'])
 */
export function formatDiskTooltip(file, mountedIn = []) {
  const isFloppy = fitsDrive(file, 0)
  const isHd = fitsDrive(file, 2)
  const formatLabel = isFloppy
    ? (file.wozVersion ? `WOZ ${file.wozVersion}` : 'WOZ')
    : isHd
    ? (file.name.toLowerCase().endsWith('.2mg') ? '2IMG' : file.name.toLowerCase().endsWith('.hdv') ? 'HDV' : 'ProDOS PO')
    : 'Disk Image'
  const typeLabel = isFloppy
    ? `5.25" Floppy Disk II (${formatLabel}, Slot 6)`
    : isHd
    ? `SmartPort ProDOS Hard Disk (${formatLabel}, Slot 7)`
    : 'Disk Image'
  const mountStatus = mountedIn.length > 0
    ? `Mounted in: ${mountedIn.join(', ')}`
    : 'Not mounted (click to load into a drive)'
  const shortName = from83(file.short)
  const extFrag = file.fragmented ? '\nStatus: Fragmented (cannot be streamed by FPGA)' : ''

  const lines = [
    `Disk: ${file.name}`,
    `FAT 8.3: ${shortName}`,
    `Size: ${file.size >= 1 << 20 ? (file.size / (1 << 20)).toFixed(1) + ' MB' : Math.round(file.size / 1024) + ' KB'} (${file.size.toLocaleString()} bytes)`,
    `Type: ${typeLabel}`,
    `Format: ${formatLabel}`,
    `Status: ${mountStatus}`,
  ]
  return lines.join('\n') + extFrag
}

/**
 * What to store for an uploaded file: the bytes, and the name.  A floppy
 * (.dsk .do .nib .woz, or a 140K .po) becomes a WOZ 2 .woz; a .2mg becomes
 * .po, its header stripped, so the blocks start on a sector.
 *
 * @param {string} name
 * @param {Uint8Array} data
 */
export function prepareCardFile(name, data) {
  const e = ext(name)
  if (['dsk', 'do', 'nib', 'woz'].includes(e) || (e === 'po' && data.length === DISK_BYTES)) {
    try {
      return toWoz(name, data)
    } catch (err) {
      throw new Error(`${name}: ${err.message.replace(/^.*?: /, '')}`)
    }
  }
  if (['hdv', 'po', '2mg'].includes(e)) {
    const blocks = validateHardDiskImage(data)
    return { name: e === '2mg' ? name.replace(/\.2mg$/i, '.po') : name, data: blocks }
  }
  throw new Error(`${name}: not a disk image (.dsk .do .po .nib .woz .hdv .2mg).`)
}
