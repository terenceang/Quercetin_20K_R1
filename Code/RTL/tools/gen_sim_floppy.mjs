// Generate the floppy image sim/tb_disk2.v boots from.
//
//   node Code/RTL/tools/gen_sim_floppy.mjs
//
// Writes build/sim_floppy.hex (a WOZ as 16-bit words, low byte = even byte, the
// shape the DDR3 region holds) and build/sim_floppy_dsk.hex (the DOS-order .dsk
// it was made from, for the bench to compare decoded sectors against).
//
// These two files used to be required by tb_disk2 and produced by nothing in
// this repository -- the generator lived only in the sibling apple2e_TP20K
// project -- so the bench silently loaded x on a clean clone. run_sim.py now
// SKIPs it rather than pretending to pass, and this fills the gap.
//
// The content is a deterministic pattern, not a real disk: the bench is the 6502
// side, so it only has to round-trip through the Disk II encode/decode.
import { writeFileSync, mkdirSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { dskToWoz } from '../../Web/src/woz.js'

const here = dirname(fileURLToPath(import.meta.url))
const rtl = resolve(here, '..')
const out = resolve(rtl, 'build')

const SECTOR = 256
const TRACKS = 35
const DSK_BYTES = TRACKS * 16 * SECTOR // 143,360

/** The pattern tb_disk2's expectations are built on (same function as the bench). */
const pat = (id, o) => (o * 7 + id * 13 + (o >>> 9)) & 0xff
const fill = (id, n) => Uint8Array.from({ length: n }, (_, o) => pat(id, o))

const dsk = fill(6, DSK_BYTES)
const woz = dskToWoz(dsk)

/** Bytes to 16-bit words, low byte first, one word a line. */
function wordsHex(bytes) {
  let s = ''
  for (let i = 0; i < bytes.length; i += 2) {
    s += (((bytes[i + 1] ?? 0) << 8) | bytes[i]).toString(16).padStart(4, '0') + '\n'
  }
  return s
}

mkdirSync(out, { recursive: true })
writeFileSync(resolve(out, 'sim_floppy.hex'), wordsHex(woz))
writeFileSync(
  resolve(out, 'sim_floppy_dsk.hex'),
  Array.from(dsk, (b) => b.toString(16).padStart(2, '0')).join('\n') + '\n',
)

const words = Math.ceil(woz.length / 2)
console.log(`build/sim_floppy.hex: ${woz.length} bytes of WOZ (${words} words)`)
console.log(`build/sim_floppy_dsk.hex: ${dsk.length} bytes`)
if (words !== 117248) {
  console.error(
    `WARNING: tb_disk2 declares WORDS = 117248 but this image is ${words} words.` +
      ' The bench will truncate or read x; check dskToWoz before trusting it.',
  )
  process.exitCode = 1
}
