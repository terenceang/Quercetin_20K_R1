// Generate the floppy image the SoftCard boots CP/M from.
//
//   node Code/RTL/tools/gen_softcard_floppy.mjs [path/to/cpm.dsk]
//
// Default: Machine/Disks/CPM1.PO (CP/M 2.20B, the regression disk; PRD 18 decision 32).
// CPM226.dsk is for the aux-slot card, and is ProDOS order: rename it .po before converting.
//
// Two outputs, both the same WOZ 2 file:
//   build/softcard_floppy.hex  the shape the DDR3 floppy region holds -- 16-bit
//                              words, low byte first -- for sim/tb_softcard_boot.v
//                              (and tb_disk2's build/sim_floppy.hex).
//   build/<name>.woz           the file itself, for the board: slot 6's mount
//                              streams a WOZ, so this is what goes on the SD
//                              card (see "Board test" in the printed output).
//
// The conversion is `toWoz()` from Web/src/woz.js, the same call the board
// makes when a .dsk/.do/.po/.woz is uploaded, so the bench boots the bytes the
// hardware would boot: a .dsk/.do as DOS order, a .po as ProDOS order, a .woz
// as itself.
import { readFileSync, writeFileSync, mkdirSync, existsSync } from 'node:fs'
import { dirname, resolve, basename } from 'node:path'
import { fileURLToPath } from 'node:url'
import { toWoz } from '../../Web/src/woz.js'

const here = dirname(fileURLToPath(import.meta.url))
const rtl = resolve(here, '..')
const repo = resolve(rtl, '..', '..')
const out = resolve(rtl, 'build')

const src = process.argv[2] ?? resolve(repo, 'Machine/Disks/CPM1.PO')
if (!existsSync(src)) {
  console.error(`no such disk image: ${src}`)
  console.error('usage: node Code/RTL/tools/gen_softcard_floppy.mjs [cpm.dsk|.do|.po|.woz]')
  process.exitCode = 1
} else {
  const { name, data } = toWoz(basename(src), new Uint8Array(readFileSync(src)))

  /** Bytes to 16-bit words, low byte first, one word a line. */
  function wordsHex(bytes) {
    let s = ''
    for (let i = 0; i < bytes.length; i += 2) {
      s += (((bytes[i + 1] ?? 0) << 8) | bytes[i]).toString(16).padStart(4, '0') + '\n'
    }
    return s
  }

  mkdirSync(out, { recursive: true })
  writeFileSync(resolve(out, 'softcard_floppy.hex'), wordsHex(data))
  console.log(`build/softcard_floppy.hex: ${data.length} bytes of WOZ (${Math.ceil(data.length / 2)} words) from ${name}`)

  const wozPath = resolve(out, name)
  writeFileSync(wozPath, data)
  console.log(`build/${name}: the same WOZ, for the board:`)
  console.log(`  python Tools/upload_disk_file.py "build/${name}" "/sdcard/Disks/${name}" COM49 1000000`)
  console.log(`  console: unmount s7d1   (CP/M must boot with no hard disk mounted)`)
  console.log(`  console: mount s6d1 ${name}`)
}
