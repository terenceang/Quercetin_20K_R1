import { useCallback, useMemo, useRef, useState } from 'react'
import {
  checkRomsAgainstManifest,
  parseBundleZip,
  type ParsedBundle,
  type RomCheckItem,
} from './bundle'
import { flashEsp32, flashFpga, uploadRoms, waitForEsp32Ready } from './serialFlasher'

type StepState = 'pending' | 'active' | 'done' | 'error'

interface StepStatus {
  label: string
  state: StepState
  progress: number
  detail: string
}

const INITIAL_STEPS: StepStatus[] = [
  { label: '1. Flash Copper (ESP32-S3)', state: 'pending', progress: 0, detail: '' },
  { label: '2. Boot ESP32-S3 Console', state: 'pending', progress: 0, detail: '' },
  { label: '3. Stage Apple //e ROMs', state: 'pending', progress: 0, detail: '' },
  { label: '4. Program Silicon (FPGA)', state: 'pending', progress: 0, detail: '' },
]

export default function App() {
  const canSerial = typeof navigator !== 'undefined' && 'serial' in navigator

  const [bundle, setBundle] = useState<ParsedBundle | null>(null)
  const [bundleError, setBundleError] = useState<string | null>(null)
  const [bundleLoading, setBundleLoading] = useState(false)

  const [romFiles, setRomFiles] = useState<Map<string, File>>(new Map())
  const [romChecks, setRomChecks] = useState<RomCheckItem[]>([])

  const [baud, setBaud] = useState<number>(921600)
  const [sramOnly, setSramOnly] = useState<boolean>(false)

  const [flashing, setFlashing] = useState(false)
  const [done, setDone] = useState(false)
  const [flashError, setFlashError] = useState<string | null>(null)
  const [steps, setSteps] = useState<StepStatus[]>(INITIAL_STEPS)
  const [logs, setLogs] = useState<string[]>([])

  const bundleInputRef = useRef<HTMLInputElement>(null)
  const romFilesInputRef = useRef<HTMLInputElement>(null)
  const romFolderInputRef = useRef<HTMLInputElement>(null)
  const logRef = useRef<HTMLPreElement>(null)

  const appendLog = useCallback((line: string) => {
    setLogs((prev) => [...prev.slice(-250), line])
    requestAnimationFrame(() => {
      if (logRef.current) logRef.current.scrollTop = logRef.current.scrollHeight
    })
  }, [])

  const updateStep = useCallback((idx: number, patch: Partial<StepStatus>) => {
    setSteps((prev) => prev.map((s, i) => (i === idx ? { ...s, ...patch } : s)))
  }, [])

  const recheckRoms = useCallback(async (b: ParsedBundle | null, files: Map<string, File>) => {
    if (!b) {
      setRomChecks([])
      return
    }
    const res = await checkRomsAgainstManifest(b.manifest, files)
    setRomChecks(res)
  }, [])

  const handleBundleFile = async (file: File) => {
    setBundleLoading(true)
    setBundleError(null)
    setDone(false)
    setFlashError(null)
    try {
      const parsed = await parseBundleZip(file)
      setBundle(parsed)
      await recheckRoms(parsed, romFiles)
    } catch (e) {
      setBundle(null)
      setRomChecks([])
      setBundleError(e instanceof Error ? e.message : String(e))
    } finally {
      setBundleLoading(false)
    }
  }

  const handleRomFileList = async (list: FileList | File[]) => {
    const next = new Map(romFiles)
    for (const f of Array.from(list)) {
      next.set(f.name, f)
    }
    setRomFiles(next)
    await recheckRoms(bundle, next)
  }

  const allRomsOk = useMemo(
    () => Boolean(bundle) && romChecks.length > 0 && romChecks.every((r) => r.status === 'ok'),
    [bundle, romChecks],
  )

  const startFlash = async () => {
    if (!bundle || !allRomsOk || !canSerial) return
    setFlashing(true)
    setDone(false)
    setFlashError(null)
    setLogs([])
    setSteps(INITIAL_STEPS.map((s) => ({ ...s })))

    let port: SerialPort | null = null
    try {
      port = await navigator.serial.requestPort({
        filters: [{ usbVendorId: 0x1a86, usbProductId: 0x7523 }, { usbVendorId: 0x1a86 }],
      }).catch(async (err: unknown) => {
        // If user cancelled or filter wasn't matched, allow unfiltered picker only if not user abort
        if (err instanceof DOMException && err.name === 'NotFoundError') {
          throw err
        }
        return navigator.serial.requestPort()
      })

      // Step 1: Copper (ESP32-S3)
      updateStep(0, { state: 'active', progress: 0, detail: 'Connecting...' })
      await flashEsp32(port, bundle.firmwareMerged, baud, appendLog, (pct, detail) => {
        updateStep(0, { progress: pct, detail: detail ?? '' })
      })
      updateStep(0, { state: 'done', progress: 100, detail: 'Updated' })

      // Step 2: Wait for ESP32 boot
      updateStep(1, { state: 'active', progress: 50, detail: 'Booting...' })
      await waitForEsp32Ready(port, appendLog)
      updateStep(1, { state: 'done', progress: 100, detail: 'Console ready' })

      // Step 3: Upload ROMs
      updateStep(2, { state: 'active', progress: 0, detail: `Uploading ${romChecks.length} ROMs...` })
      const readyRoms = romChecks.map((r) => ({ name: r.rom.file, data: r.data! }))
      await uploadRoms(port, readyRoms, appendLog, (pct, detail) => {
        updateStep(2, { progress: pct, detail: detail ?? '' })
      })
      updateStep(2, { state: 'done', progress: 100, detail: `${readyRoms.length} ROMs verified` })

      // Step 4: Silicon (FPGA)
      updateStep(3, { state: 'active', progress: 0, detail: sramOnly ? 'Loading SRAM...' : 'Programming SOM Flash...' })
      await flashFpga(port, bundle.bitstream, sramOnly, appendLog, (pct, detail) => {
        updateStep(3, { progress: pct, detail: detail ?? '' })
      })
      updateStep(3, { state: 'done', progress: 100, detail: 'Verified' })

      appendLog(`Done! Quercetin //e is now running profile '${bundle.manifest.profile}'.`)
      setDone(true)
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e)
      setFlashError(msg)
      appendLog(`ERROR: ${msg}`)
      setSteps((prev) =>
        prev.map((s) => (s.state === 'active' ? { ...s, state: 'error', detail: 'Failed' } : s)),
      )
    } finally {
      setFlashing(false)
    }
  }

  return (
    <div className="wf-app">
      <header className="wf-header">
        <div className="wf-brand">
          <span className="wf-badge">apple //e</span>
          <div>
            <h1>Quercetin 20K — Browser Web Flasher</h1>
            <p className="wf-sub">Zero-install USB-C flasher for Copper (ESP32-S3), ROMs, and Silicon (Tang Primer 20K)</p>
          </div>
        </div>
        <span className="wf-pill">No Python Required</span>
      </header>

      {!canSerial && (
        <div className="wf-alert error" role="alert">
          <strong>Web Serial not supported in this browser.</strong> Please open this page in desktop{' '}
          <strong>Google Chrome</strong> or <strong>Microsoft Edge</strong> over HTTPS or <code>localhost</code>.
        </div>
      )}

      <main className="wf-grid">
        {/* Step 1: Bundle */}
        <section className="wf-card">
          <div className="wf-card-head">
            <h2>1. Machine Firmware Bundle</h2>
            {bundle && <span className="wf-tag ok">CRC Verified</span>}
          </div>
          <div
            className={'wf-dropzone' + (bundle ? ' loaded' : '')}
            onDragOver={(e) => e.preventDefault()}
            onDrop={(e) => {
              e.preventDefault()
              const f = e.dataTransfer.files?.[0]
              if (f) void handleBundleFile(f)
            }}
            onClick={() => bundleInputRef.current?.click()}
          >
            <input
              ref={bundleInputRef}
              type="file"
              accept=".zip"
              hidden
              onChange={(e) => {
                const f = e.target.files?.[0]
                e.target.value = ''
                if (f) void handleBundleFile(f)
              }}
            />
            {bundleLoading ? (
              <span>Verifying bundle checksums...</span>
            ) : bundle ? (
              <div className="wf-bundle-info">
                <strong>{bundle.fileName}</strong>
                <span>
                  Profile: <code>{bundle.manifest.profile}</code> &middot; Commit{' '}
                  <code>{bundle.manifest.git_commit ?? 'unknown'}</code>
                </span>
                <span className="wf-dim">{bundle.manifest.description}</span>
              </div>
            ) : (
              <span>Drop <code>q2e_bundle_*.zip</code> here, or click to browse</span>
            )}
          </div>
          {bundleError && <div className="wf-alert error">{bundleError}</div>}

          {bundle?.manifest.slots && (
            <div className="wf-slots">
              {Object.entries(bundle.manifest.slots).map(([slot, card]) => (
                <span key={slot} className="wf-slot-chip">
                  <b>S{slot}:</b> {card}
                </span>
              ))}
            </div>
          )}
        </section>

        {/* Step 2: ROMs */}
        <section className="wf-card">
          <div className="wf-card-head">
            <h2>2. Apple //e ROM Dumps</h2>
            {bundle && (
              <span className={'wf-tag ' + (allRomsOk ? 'ok' : 'warn')}>
                {romChecks.filter((r) => r.status === 'ok').length}/{romChecks.length} Ready
              </span>
            )}
          </div>
          <p className="wf-hint">
            ROM dumps are copyrighted and not shipped in the bundle. Drop your ROM files or select your{' '}
            <code>Machine/ROMs</code> folder.
          </p>
          <div
            className="wf-dropzone"
            onDragOver={(e) => e.preventDefault()}
            onDrop={(e) => {
              e.preventDefault()
              if (e.dataTransfer.files?.length) void handleRomFileList(e.dataTransfer.files)
            }}
          >
            <div className="wf-rom-btns">
              <button type="button" onClick={() => romFilesInputRef.current?.click()}>
                Select ROM Files…
              </button>
              <button
                type="button"
                onClick={() => romFolderInputRef.current?.click()}
              >
                Select ROMs Folder…
              </button>
            </div>
            <input
              ref={romFilesInputRef}
              type="file"
              multiple
              hidden
              onChange={(e) => {
                if (e.target.files?.length) void handleRomFileList(e.target.files)
                e.target.value = ''
              }}
            />
            <input
              ref={romFolderInputRef}
              type="file"
              multiple
              // @ts-expect-error webkitdirectory is supported in Chromium/Edge
              webkitdirectory=""
              hidden
              onChange={(e) => {
                if (e.target.files?.length) void handleRomFileList(e.target.files)
                e.target.value = ''
              }}
            />
          </div>

          {bundle && (
            <ul className="wf-rom-list">
              {romChecks.map((item) => (
                <li key={item.rom.file} className={'wf-rom-item ' + item.status}>
                  <span className="wf-rom-dot" />
                  <div className="wf-rom-meta">
                    <strong>{item.rom.file}</strong>
                    <span>{item.rom.what}</span>
                    <small>{item.detail}</small>
                  </div>
                </li>
              ))}
            </ul>
          )}
        </section>

        {/* Step 3: Flash */}
        <section className="wf-card wf-card-wide">
          <div className="wf-card-head">
            <h2>3. Connect &amp; Flash over USB-C</h2>
            <div className="wf-opts">
              <label>
                Baud:
                <select value={baud} onChange={(e) => setBaud(Number(e.target.value))} disabled={flashing}>
                  <option value={921600}>921600 (Fast)</option>
                  <option value={460800}>460800 (Safe)</option>
                  <option value={115200}>115200 (Slow)</option>
                </select>
              </label>
              <label className="wf-chk">
                <input
                  type="checkbox"
                  checked={sramOnly}
                  onChange={(e) => setSramOnly(e.target.checked)}
                  disabled={flashing}
                />
                FPGA SRAM only (volatile test)
              </label>
            </div>
          </div>

          <p className="wf-hint">
            Ensure jumper <strong>JP1</strong> is on pins <strong>1–2</strong> and close any other serial monitor
            holding the COM port.
          </p>

          <div className="wf-action-row">
            <button
              type="button"
              className="wf-btn-primary"
              disabled={!canSerial || !bundle || !allRomsOk || flashing}
              onClick={() => void startFlash()}
            >
              {flashing ? 'Flashing in progress...' : '⚡ Connect USB & Flash Board'}
            </button>
          </div>

          <div className="wf-steps">
            {steps.map((s) => (
              <div key={s.label} className={'wf-step ' + s.state}>
                <div className="wf-step-top">
                  <span>{s.label}</span>
                  <span className="wf-step-detail">{s.detail}</span>
                </div>
                <div className="wf-bar">
                  <div className="wf-bar-fill" style={{ width: `${s.progress}%` }} />
                </div>
              </div>
            ))}
          </div>

          {flashError && (
            <div className="wf-alert error" role="alert">
              <strong>Flashing failed:</strong> {flashError}
            </div>
          )}

          {done && (
            <div className="wf-alert ok" role="status">
              <strong>Flashing Complete!</strong> Quercetin //e is now running profile{' '}
              <code>{bundle?.manifest.profile}</code>. You can now open the Q2e Web Companion.
            </div>
          )}

          {logs.length > 0 && (
            <details className="wf-log-details" open={Boolean(flashError)}>
              <summary>Flasher Log ({logs.length} lines)</summary>
              <pre ref={logRef} className="wf-log">
                {logs.join('\n')}
              </pre>
            </details>
          )}
        </section>
      </main>
    </div>
  )
}
