// Convert Machine/Disks/Fidelity.dsk to the WOZ the slot-6 store plays.
//
//   python Tools/gen_fidelity_disk.py   # writes Fidelity.dsk
//   node Tools/gen_fidelity_woz.mjs     # writes Fidelity.woz
//
// The .dsk is 35 tracks x 16 sectors x 256 bytes, DOS order; dskToWoz is the
// same conversion the Web UI applies to an upload.
import { readFileSync, writeFileSync, existsSync } from 'node:fs'
import { resolve, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { dskToWoz } from '../Code/Web/src/woz.js'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const dskPath = resolve(root, 'Machine/Disks/Fidelity.dsk')
const wozPath = resolve(root, 'Machine/Disks/Fidelity.woz')

if (!existsSync(dskPath)) {
  console.error('run: python Tools/gen_fidelity_disk.py first')
  process.exit(1)
}
const dsk = new Uint8Array(readFileSync(dskPath))
const woz = dskToWoz(dsk)
writeFileSync(wozPath, woz)
console.log(`${wozPath}: ${woz.length} bytes`)
