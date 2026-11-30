// ============================================================================
//  disk.js -- disk geometry, and the checks an uploaded image has to pass.
//
//  This file used to carry a whole debugger disk protocol as well: `i` (status),
//  `y` (reload), `b` (read sectors), `u` (write sectors) and the `S:ssss` status
//  line.  None of those commands exist in the firmware any more -- the board is
//  configured and driven over /api/disks -- so the code could not run, and it is
//  worse than absent: it read as a protocol someone might "fix" the firmware to
//  match.  The upload path uses /api/disks/upload and FILE_WRITE (transfer.js) instead.
// ============================================================================

export const TRACKS = 35
export const SECTORS_PER_TRACK = 16
export const SECTOR_BYTES = 256
export const TRACK_BYTES = SECTORS_PER_TRACK * SECTOR_BYTES // 4096
export const DISK_BYTES = TRACKS * TRACK_BYTES // 143360

/** The largest volume the slot 7 hardware addresses: prodos_hd.v counts
 * blocks in 16 bits, so 65,535 blocks — one block under 32 MB. */
export const HD_BLOCK_BYTES = 512
export const HD_MAX_BLOCKS = 65535

/**
 * @typedef {{
 *   present: boolean[],
 *   fail: boolean[],
 *   fsOk: boolean,
 *   busy: boolean,
 *   loading: boolean,
 *   error: number | null,
 * }} CardStatus
 * Per drive (S6D1 S6D2 S7D1 S7D2).  The board reports `present` and `fail`
 * (GET /api/disks: `mounted` and `failed`) and whether A2CONFIG.TXT could be
 * read (`config_ok`, which becomes `fsOk`).  `busy`/`loading` are always false:
 * nothing on the board loads in the background.
 */

/**
 * The blocks of a hard-disk image, checked the way the slot 7 driver needs them:
 * a whole number of 512-byte blocks, up to 32 MB, with a .2mg header stripped.
 *
 * @param {ArrayBuffer | Uint8Array} buffer
 * @returns {Uint8Array} the blocks
 */
export function validateHardDiskImage(buffer) {
  let data = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer)
  if (data.length >= 64 && String.fromCharCode(...data.subarray(0, 4)) === '2IMG') {
    const v = new DataView(data.buffer, data.byteOffset, data.byteLength)
    if (v.getUint32(0x0c, true) !== 1) throw new Error('2IMG image is not in ProDOS order.')
    const off = v.getUint32(0x18, true)
    data = data.subarray(off, off + v.getUint32(0x1c, true))
  }
  if (data.length === 0 || data.length % HD_BLOCK_BYTES || data.length > HD_MAX_BLOCKS * HD_BLOCK_BYTES) {
    throw new Error(
      `Invalid hard-disk image: expected a whole number of 512-byte blocks up to 32 MB, got ${data.length.toLocaleString()} bytes.`,
    )
  }
  return data
}

/**
 * Create a blank ProDOS-formatted hard disk image (.hdv).
 * @param {number} blocks  Number of 512-byte blocks (16..65535)
 * @param {string} volumeName  ProDOS volume name (up to 15 chars: A-Z, 0-9, '.')
 * @returns {{ name: string, data: Uint8Array }}
 */
export function blankProdosHd(blocks = 1600, volumeName = 'NEW.HD') {
  const n = Math.max(16, Math.min(HD_MAX_BLOCKS, Math.floor(blocks)))
  let vol = (volumeName || 'NEW.HD').toUpperCase().replace(/[^A-Z0-9.]/g, '')
  if (!vol || !/^[A-Z]/.test(vol)) vol = 'H' + vol
  vol = vol.slice(0, 15)

  const data = new Uint8Array(n * HD_BLOCK_BYTES)
  const v = new DataView(data.buffer)

  // Blocks 2..5: Volume Directory linked list (4 blocks)
  for (let b = 2; b <= 5; b++) {
    const off = b * HD_BLOCK_BYTES
    v.setUint16(off + 0, b === 2 ? 0 : b - 1, true)
    v.setUint16(off + 2, b === 5 ? 0 : b + 1, true)
  }

  // Volume Directory Header at Block 2, offset 4
  const hdr = 2 * HD_BLOCK_BYTES + 4
  data[hdr + 0x00] = 0xf0 | vol.length
  for (let i = 0; i < vol.length; i++) data[hdr + 0x01 + i] = vol.charCodeAt(i)
  data[hdr + 0x1e] = 0xc3 // access: destroy, rename, read, write
  data[hdr + 0x1f] = 0x27 // entry_length = 39
  data[hdr + 0x20] = 0x0d // entries_per_block = 13
  v.setUint16(hdr + 0x21, 0, true) // file_count = 0
  v.setUint16(hdr + 0x23, 6, true) // bit_map_pointer = block 6
  v.setUint16(hdr + 0x25, n, true) // total_blocks

  // Block 6+: Volume Bitmap (1 = free, 0 = used, MSB first per byte)
  const bitmapBlocks = Math.ceil(n / (HD_BLOCK_BYTES * 8))
  const usedBlocks = 6 + bitmapBlocks
  const bmOff = 6 * HD_BLOCK_BYTES
  for (let b = usedBlocks; b < n; b++) {
    data[bmOff + (b >> 3)] |= 0x80 >> (b & 7)
  }

  return { name: `${vol}.hdv`, data }
}
