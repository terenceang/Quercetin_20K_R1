import { ESPLoader, Transport } from 'esptool-js'
import type { ParsedBitstream } from './bundle'
import { crc32, crc32Hex } from './crc32'

export type LogFn = (line: string) => void
export type ProgressFn = (pct: number, detail?: string) => void

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms))

function u32le(n: number): Uint8Array {
  const b = new Uint8Array(4)
  new DataView(b.buffer).setUint32(0, n >>> 0, true)
  return b
}

function readU32le(b: Uint8Array, at: number): number {
  return new DataView(b.buffer, b.byteOffset, b.length).getUint32(at, true)
}

async function safeClosePort(port: SerialPort) {
  try {
    if (port.readable || port.writable) {
      await port.close()
    }
  } catch {
    // ignore close errors during cleanup
  }
}

async function openRawPort(port: SerialPort, baudRate: number) {
  await safeClosePort(port)
  await port.open({ baudRate })
  // Keep EN/IO0 released so opening doesn't reset the ESP32
  await port.setSignals({ dataTerminalReady: false, requestToSend: false })
}

class SerialLineReader {
  private buf = new Uint8Array(0)
  private reader: ReadableStreamDefaultReader<Uint8Array> | null = null
  private cancelled = false

  constructor(private port: SerialPort) {}

  start() {
    if (!this.port.readable) throw new Error('Serial port is not readable')
    this.reader = this.port.readable.getReader()
    void this.pump()
  }

  private async pump() {
    if (!this.reader) return
    try {
      while (!this.cancelled) {
        const { value, done } = await this.reader.read()
        if (done) break
        if (value && value.length > 0) {
          const next = new Uint8Array(this.buf.length + value.length)
          next.set(this.buf)
          next.set(value, this.buf.length)
          this.buf = next
        }
      }
    } catch {
      // stream closed or cancelled
    }
  }

  clear() {
    this.buf = new Uint8Array(0)
  }

  async stop() {
    this.cancelled = true
    if (this.reader) {
      try {
        await this.reader.cancel()
      } catch {
        // ignore
      }
      try {
        this.reader.releaseLock()
      } catch {
        // ignore
      }
      this.reader = null
    }
  }

  async takeBytes(n: number, timeoutMs: number): Promise<Uint8Array | null> {
    const deadline = Date.now() + timeoutMs
    while (Date.now() < deadline) {
      if (this.buf.length >= n) {
        const out = this.buf.slice(0, n)
        this.buf = this.buf.slice(n)
        return out
      }
      await sleep(10)
    }
    return null
  }

  async waitForLine(re: RegExp, timeoutMs: number, log?: LogFn): Promise<string | null> {
    const deadline = Date.now() + timeoutMs
    let seenOffset = 0
    while (Date.now() < deadline) {
      const nl = this.buf.indexOf(10, seenOffset)
      if (nl >= 0) {
        const line = new TextDecoder().decode(this.buf.subarray(seenOffset, nl)).trim()
        seenOffset = nl + 1
        if (line && log && /(fpga_|copper_|load:|flash:|FPGA_|FILE_)/.test(line)) {
          log(`  ${line}`)
        }
        if (re.test(line)) {
          this.buf = this.buf.slice(seenOffset)
          return line
        }
        continue
      }
      await sleep(20)
    }
    return null
  }
}

async function writeBytes(port: SerialPort, data: Uint8Array) {
  if (!port.writable) throw new Error('Serial port is not writable')
  const writer = port.writable.getWriter()
  try {
    await writer.write(data)
  } finally {
    writer.releaseLock()
  }
}

export async function flashEsp32(
  port: SerialPort,
  firmwareMerged: Uint8Array,
  baud: number,
  log: LogFn,
  onProgress: ProgressFn,
) {
  await safeClosePort(port)
  const transport = new Transport(port, true)
  const terminal = {
    clean: () => {},
    writeLine: (data: string) => {
      if (data.trim()) log(data.trim())
    },
    write: (data: string) => {
      const s = data.replace(/\r/g, '').trim()
      if (s) log(s)
    },
  }

  const loader = new ESPLoader({
    transport,
    baudrate: baud,
    romBaudrate: 115200,
    terminal,
  })

  try {
    log(`Connecting to ESP32-S3 bootloader at ${baud} baud...`)
    await loader.main()
    log(`Connected: ${loader.chip.CHIP_NAME}`)

    await loader.writeFlash({
      fileArray: [{ data: firmwareMerged, address: 0x0 }],
      flashSize: 'keep',
      flashMode: 'keep',
      flashFreq: 'keep',
      eraseAll: false,
      compress: true,
      reportProgress: (_idx, written, total) => {
        const pct = total > 0 ? Math.round((written / total) * 100) : 0
        onProgress(pct, `${written.toLocaleString()} / ${total.toLocaleString()} bytes`)
      },
    })

    onProgress(100, 'Resetting ESP32-S3...')
    await loader.after('hard_reset')
  } finally {
    try {
      await transport.disconnect()
    } catch {
      // ignore
    }
    await safeClosePort(port)
  }
}

export async function waitForEsp32Ready(port: SerialPort, log: LogFn) {
  log('Waiting for ESP32-S3 to boot into application console...')
  await sleep(2500)
  const deadline = Date.now() + 8000
  while (Date.now() < deadline) {
    try {
      await openRawPort(port, 115200)
      await writeBytes(port, new TextEncoder().encode('\r\n'))
      await sleep(400)
      await safeClosePort(port)
      await sleep(300)
      return
    } catch {
      await safeClosePort(port)
      await sleep(500)
    }
  }
  log('Port took longer than expected to settle; continuing...')
}

export async function uploadRoms(
  port: SerialPort,
  roms: Array<{ name: string; data: Uint8Array }>,
  log: LogFn,
  onProgress: ProgressFn,
) {
  const PACKET = 4096
  const BAUD = 115200
  const WAIT_MS = (2 * (PACKET + 8) * 10 * 1000) / BAUD + 300
  const totalBytes = roms.reduce((acc, r) => acc + r.data.length, 0)
  let sentTotal = 0

  await openRawPort(port, BAUD)
  const rx = new SerialLineReader(port)
  rx.start()

  try {
    // Clear any boot banner
    await writeBytes(port, new TextEncoder().encode('\r\n'))
    await sleep(300)
    rx.clear()

    for (const { name, data } of roms) {
      const hex = crc32Hex(data)
      const cmd = `FILE_WRITE /spiffs/roms/${name} ${data.length} ${hex} ${BAUD}\n`
      await writeBytes(port, new TextEncoder().encode(cmd))

      const ready = await rx.waitForLine(/FILE_WRITE (READY|OK|FAIL)/, 5000, log)
      if (!ready || !ready.includes('READY')) {
        throw new Error(`Board did not accept FILE_WRITE for ${name}: ${ready ?? 'timeout'}`)
      }
      await sleep(100)
      rx.clear()

      let next = 0
      let tries = 0
      while (next < data.length) {
        const head = u32le(next)
        const body = data.subarray(next, next + PACKET)
        const summed = new Uint8Array(4 + body.length)
        summed.set(head)
        summed.set(body, 4)
        const pkt = new Uint8Array(8 + body.length)
        pkt.set(head)
        pkt.set(u32le(crc32(summed)), 4)
        pkt.set(body, 8)

        rx.clear()
        await writeBytes(port, pkt)

        const ans = await rx.takeBytes(9, WAIT_MS)
        const off = ans && ans[0] === 0x41 ? readU32le(ans, 1) : -1
        const good = off >= 0 && readU32le(ans!, 5) === (~off >>> 0) && off <= data.length
        if (good && off > next) {
          sentTotal += off - next
          next = off
          tries = 0
          onProgress(totalBytes > 0 ? Math.round((sentTotal / totalBytes) * 100) : 100, name)
          continue
        }
        if (good) next = off
        if (++tries >= 20) {
          throw new Error(`ROM transfer failed for ${name} at offset ${next}`)
        }
      }

      const end = await rx.waitForLine(/FILE_WRITE (OK|FAIL)/, 15000, log)
      if (!end || !end.includes('OK')) {
        throw new Error(`ROM verification failed for ${name}: ${end ?? 'timeout'}`)
      }
      log(`  ${name} (${data.length} bytes) OK`)
    }
  } finally {
    await rx.stop()
    await safeClosePort(port)
  }
}

export async function flashFpga(
  port: SerialPort,
  bitstream: ParsedBitstream,
  sramOnly: boolean,
  log: LogFn,
  onProgress: ProgressFn,
) {
  const kw = sramOnly ? 'FPGA_SRAM' : 'FPGA_FLASH'
  const fpgaBaud = 1000000
  const data = bitstream.data
  const dataCrc = crc32Hex(data)

  for (let attempt = 0; attempt < 5; attempt++) {
    await openRawPort(port, 115200)
    const rx = new SerialLineReader(port)
    rx.start()

    try {
      await writeBytes(port, new TextEncoder().encode('\r\n'))
      await sleep(400)
      rx.clear()

      const cmd = `${kw} ${data.length} ${dataCrc} ${bitstream.checksumHex} ${fpgaBaud}\n`
      await writeBytes(port, new TextEncoder().encode(cmd))

      const ready = await rx.waitForLine(new RegExp(`^${kw}`), 8000, log)
      if (!ready || !ready.startsWith(`${kw} READY`)) {
        log(`Attempt ${attempt + 1}: board returned ${ready ?? 'timeout'}, retrying...`)
        await rx.stop()
        await safeClosePort(port)
        await sleep(1000)
        continue
      }

      await rx.stop()
      await sleep(100)

      // Switch to 1 Mbaud for bitstream payload
      await openRawPort(port, fpgaBaud)
      const CHUNK = 16384
      for (let off = 0; off < data.length; off += CHUNK) {
        const slice = data.subarray(off, Math.min(off + CHUNK, data.length))
        await writeBytes(port, slice)
        const pct = Math.round(((off + slice.length) / data.length) * 50)
        onProgress(pct, `Uploading bitstream (${Math.round(((off + slice.length) / data.length) * 100)}%)`)
      }
      await sleep(80)

      // Switch back to 115200 to read flash/verify result
      await openRawPort(port, 115200)
      const rxResult = new SerialLineReader(port)
      rxResult.start()
      onProgress(60, sramOnly ? 'Configuring FPGA SRAM...' : 'Erasing, writing & verifying SOM flash...')

      try {
        const res = await rxResult.waitForLine(new RegExp(`^${kw} `), sramOnly ? 60000 : 120000, log)
        if (!res) {
          throw new Error(`Timeout waiting for ${kw} result`)
        }
        if (res.startsWith(`${kw} FAIL transfer`)) {
          log('Transfer garbled, retrying...')
          continue
        }
        if (!res.startsWith(`${kw} OK`)) {
          throw new Error(`FPGA programming failed: ${res}`)
        }
        onProgress(100, 'Verified')
        return
      } finally {
        await rxResult.stop()
        await safeClosePort(port)
      }
    } finally {
      await rx.stop()
      await safeClosePort(port)
    }
  }

  throw new Error(`Failed to program FPGA after 5 attempts. Check that JP1 shunt is on pins 1-2.`)
}

/**
 * Mark one-shot flash-reset flag in Copper NVS and restart Copper so it stages
 * uploaded ROMs, resets machine settings/drives to profile defaults, and shows
 * the 5-second HDMI FLASHING COMPLETE notice.
 */
export async function markFlashDoneAndRestart(port: SerialPort, log: LogFn) {
  try {
    await openRawPort(port, 115200)
    const rx = new SerialLineReader(port)
    rx.start()
    try {
      await writeBytes(port, new TextEncoder().encode('\x15api 1 POST /api/system/flash_done\r\n'))
      await rx.waitForLine(/\$APE 1/, 2000)
      log('Reset-on-flash flag set; restarting Copper...')
      await writeBytes(port, new TextEncoder().encode('\x15api 2 POST /api/system/reset {"action":"esp_restart"}\r\n'))
      await rx.waitForLine(/\$APE 2|restarting/, 2000)
    } finally {
      await rx.stop()
      await safeClosePort(port)
    }
  } catch {
    // Non-fatal: board will still boot normally on next reset
  }
}
