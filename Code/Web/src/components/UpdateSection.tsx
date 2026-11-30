import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import {
  checkRomsAgainstManifest,
  parseBundleZip,
  type ParsedBundle,
  type RomCheckItem,
} from '../../../WebFlasher/src/bundle'
import { crc32Hex } from '../../../WebFlasher/src/crc32'
import { flashEsp32, flashFpga, markFlashDoneAndRestart, uploadRoms, waitForEsp32Ready } from '../../../WebFlasher/src/serialFlasher'
import { withToken } from '../api.js'
import { clearSavedRoms, isRomFileName, loadSavedRoms, saveRoms } from '../romStore'

type StepState = 'pending' | 'active' | 'done' | 'error'
type UpdateTransport = 'usb' | 'web'

interface StepStatus {
  label: string
  state: StepState
  progress: number
  detail: string
}

const USB_STEPS: StepStatus[] = [
  { label: '1. Flash Copper (ESP32-S3)', state: 'pending', progress: 0, detail: '' },
  { label: '2. Boot ESP32-S3 Console', state: 'pending', progress: 0, detail: '' },
  { label: '3. Stage Apple //e ROMs', state: 'pending', progress: 0, detail: '' },
  { label: '4. Program Silicon (FPGA)', state: 'pending', progress: 0, detail: '' },
]

const WEB_STEPS: StepStatus[] = [
  { label: '1. Stage Apple //e ROMs', state: 'pending', progress: 0, detail: '' },
  { label: '2. Program Silicon (FPGA)', state: 'pending', progress: 0, detail: '' },
  { label: '3. Flash Copper (ESP32-S3 OTA)', state: 'pending', progress: 0, detail: '' },
  { label: '4. Reboot & Reconnect', state: 'pending', progress: 0, detail: '' },
]

interface Props {
  connected: boolean
  serialConnected: boolean
  apiBase?: string
  onDisconnect?: () => void
  currentVersion?: string
  currentProfile?: string
  chip?: string
  httpOta?: boolean
  externalBundleFile?: File | null
  onFlashingChange?: (flashing: boolean) => void
  onFlashed?: () => void
}

/**
 * Firmware Update section inside ConfigPane: displays the running firmware/profile
 * and embeds the Browser Web Flasher for flashing q2e_bundle_<profile>.zip over Web Serial.
 */
export function UpdateSection({
  connected,
  serialConnected,
  apiBase = '',
  onDisconnect,
  currentVersion,
  currentProfile,
  chip,
  httpOta,
  externalBundleFile,
  onFlashingChange,
  onFlashed,
}: Props) {
  const canSerial = typeof navigator !== 'undefined' && 'serial' in navigator
  const webOtaUnsupported = Boolean(currentVersion) && !httpOta
  const defaultTransport: UpdateTransport = serialConnected ? 'usb' : connected ? 'web' : canSerial ? 'usb' : 'web'
  const [transport, setTransport] = useState<UpdateTransport>(defaultTransport)
  const [userPickedTransport, setUserPickedTransport] = useState(false)

  useEffect(() => {
    if (!userPickedTransport) {
      setTransport(serialConnected ? 'usb' : connected ? 'web' : canSerial ? 'usb' : 'web')
    }
  }, [serialConnected, connected, canSerial, userPickedTransport])

  const [bundle, setBundle] = useState<ParsedBundle | null>(null)
  const [bundleError, setBundleError] = useState<string | null>(null)
  const [bundleLoading, setBundleLoading] = useState(false)

  const [romFiles, setRomFiles] = useState<Map<string, File>>(new Map())
  const [romChecks, setRomChecks] = useState<RomCheckItem[]>([])

  const [baud, setBaud] = useState<number>(921600)
  const [sramOnly, setSramOnly] = useState<boolean>(false)

  const [flashing, setFlashing] = useState(false)

  useEffect(() => {
    onFlashingChange?.(flashing)
  }, [flashing, onFlashingChange])

  useEffect(() => {
    if (!flashing) return
    const onBeforeUnload = (e: BeforeUnloadEvent) => {
      e.preventDefault()
    }
    window.addEventListener('beforeunload', onBeforeUnload)
    return () => window.removeEventListener('beforeunload', onBeforeUnload)
  }, [flashing])
  const [done, setDone] = useState(false)
  const [flashError, setFlashError] = useState<string | null>(null)
  const [steps, setSteps] = useState<StepStatus[]>(USB_STEPS)
  const [logs, setLogs] = useState<string[]>([])

  const bundleInputRef = useRef<HTMLInputElement>(null)
  const romFilesInputRef = useRef<HTMLInputElement>(null)
  const romFolderInputRef = useRef<HTMLInputElement>(null)
  const logRef = useRef<HTMLPreElement>(null)

  const appendLog = useCallback((line: string) => {
    setLogs((prev) => [...prev.slice(-200), line])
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
    setRomChecks(await checkRomsAgainstManifest(b.manifest, files))
  }, [])

  useEffect(() => {
    let active = true
    void loadSavedRoms().then((saved) => {
      if (!active || saved.size === 0) return
      setRomFiles(saved)
    })
    return () => {
      active = false
    }
  }, [])

  useEffect(() => {
    void recheckRoms(bundle, romFiles)
  }, [bundle, romFiles, recheckRoms])

  const handleBundleFile = async (file: File) => {
    setBundleLoading(true)
    setBundleError(null)
    setDone(false)
    setFlashError(null)
    try {
      const parsed = await parseBundleZip(file)
      setBundle(parsed)
    } catch (e) {
      setBundle(null)
      setRomChecks([])
      setBundleError(e instanceof Error ? e.message : String(e))
    } finally {
      setBundleLoading(false)
    }
  }

  useEffect(() => {
    if (externalBundleFile) {
      void handleBundleFile(externalBundleFile)
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [externalBundleFile])

  const handleRomFileList = async (list: FileList | File[]) => {
    const next = new Map(romFiles)
    const added = new Map<string, File>()
    for (const f of Array.from(list)) {
      if (!isRomFileName(f.name)) continue
      next.set(f.name, f)
      added.set(f.name, f)
    }
    setRomFiles(next)
    if (added.size > 0) void saveRoms(added)
  }

  const handleClearRoms = async () => {
    setRomFiles(new Map())
    setRomChecks([])
    await clearSavedRoms()
  }

  const allRomsOk = useMemo(
    () => Boolean(bundle) && romChecks.length > 0 && romChecks.every((r) => r.status === 'ok'),
    [bundle, romChecks],
  )

  const postBinary = async (path: string, data: Uint8Array, timeoutMs = 120000) => {
    const body = new Uint8Array(data).buffer
    const res = await fetch(withToken(`${apiBase}${path}`), {
      method: 'POST',
      headers: { 'Content-Type': 'application/octet-stream' },
      body,
      signal: AbortSignal.timeout(timeoutMs),
    })
    if (!res.ok) {
      let msg = `HTTP ${res.status}`
      const text = await res.text().catch(() => '')
      try {
        const j = JSON.parse(text)
        if (j?.message) msg = j.message
      } catch {
        if (text.trim()) msg = `HTTP ${res.status}: ${text.trim()}`
      }
      if (res.status === 404 || (res.status === 400 && msg.toLowerCase().includes('body too long'))) {
        msg += ' — board firmware does not support Wi-Fi OTA yet; update once over USB-C first'
      }
      throw new Error(msg)
    }
    return res.json().catch(() => ({}))
  }

  const startWebFlash = async () => {
    if (!bundle || !allRomsOk || !connected) return
    if (webOtaUnsupported) {
      setFlashError('This board firmware does not support Wi-Fi / Web (HTTP OTA) updates yet. Flash once over USB-C first.')
      return
    }
    if (!bundle.firmwareApp) {
      setFlashError('Bundle is missing firmware_app.bin (required for Wi-Fi OTA). Rebuild the bundle or use USB-C.')
      return
    }
    setFlashing(true)
    setDone(false)
    setFlashError(null)
    setLogs([])
    setSteps(WEB_STEPS.map((s) => ({ ...s })))

    const targetProf = encodeURIComponent(bundle.manifest.profile)
    try {
      updateStep(0, { state: 'active', progress: 0, detail: `Uploading ${romChecks.length} ROMs...` })
      for (let i = 0; i < romChecks.length; i++) {
        const r = romChecks[i]
        appendLog(`Staging ROM ${r.rom.file} (${r.data!.length} bytes) via HTTP...`)
        await postBinary(`/api/update/rom?name=${encodeURIComponent(r.rom.file)}&profile=${targetProf}`, r.data!, 30000)
        const pct = Math.round(((i + 1) / romChecks.length) * 100)
        updateStep(0, { progress: pct, detail: r.rom.file })
      }
      updateStep(0, { state: 'done', progress: 100, detail: `${romChecks.length} ROMs staged` })

      updateStep(1, { state: 'active', progress: 20, detail: sramOnly ? 'Loading SRAM...' : 'Programming SOM Flash (slower over Wi-Fi)...' })
      const bsData = bundle.bitstream.data
      const bsCrc = crc32Hex(bsData)
      appendLog(`Programming FPGA (${sramOnly ? 'SRAM' : 'SOM Flash'}, ${bsData.length} bytes)...`)
      await postBinary(
        `/api/update/fpga?sram=${sramOnly ? '1' : '0'}&sum=${bundle.bitstream.checksumHex}&crc=${bsCrc}&profile=${targetProf}`,
        bsData,
        sramOnly ? 180000 : 360000,
      )
      updateStep(1, { state: 'done', progress: 100, detail: 'Verified' })

      let oldFwFallback = false
      if (!sramOnly) {
        try {
          const fd = await fetch(withToken(`${apiBase}/api/system/flash_done`), { method: 'POST', signal: AbortSignal.timeout(4000) })
          if (fd.status === 404) oldFwFallback = true
        } catch {
          oldFwFallback = true
        }
      }

      updateStep(2, { state: 'active', progress: 30, detail: `Uploading ${bundle.firmwareApp.length} bytes...` })
      appendLog(`Uploading ESP32-S3 OTA firmware (${bundle.firmwareApp.length} bytes)...`)
      await postBinary(`/api/update/ota?profile=${targetProf}`, bundle.firmwareApp, 120000)
      updateStep(2, { state: 'done', progress: 100, detail: 'OTA written' })

      updateStep(3, { state: 'active', progress: 50, detail: 'Rebooting board...' })
      appendLog('Waiting for ESP32-S3 to reboot and reconnect...')
      await new Promise((r) => setTimeout(r, 2500))
      let back = false
      for (let i = 0; i < 30; i++) {
        try {
          const r = await fetch(withToken(`${apiBase}/api/status`), { signal: AbortSignal.timeout(2000) })
          if (r.ok) {
            back = true
            break
          }
        } catch {
          // still rebooting
        }
        await new Promise((r) => setTimeout(r, 1500))
      }
      if (!back) {
        throw new Error('Board did not respond after OTA reboot (check Wi-Fi or reload page)')
      }
      if (oldFwFallback) {
        await fetch(withToken(`${apiBase}/api/config/reset`), {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ drives: true }),
          signal: AbortSignal.timeout(10000),
        }).catch(() => {})
      }
      updateStep(3, { state: 'done', progress: 100, detail: 'Online' })
      appendLog(`FLASHING COMPLETE! Quercetin //e is now running profile '${bundle.manifest.profile}' (settings & drives reset to profile defaults).`)
      setDone(true)
      onFlashed?.()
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

  const startFlash = async () => {
    if (transport === 'web') {
      await startWebFlash()
      return
    }
    if (!bundle || !allRomsOk || !canSerial) return
    setFlashing(true)
    setDone(false)
    setFlashError(null)
    setLogs([])
    setSteps(USB_STEPS.map((s) => ({ ...s })))

    try {
      if (serialConnected && onDisconnect) {
        appendLog('Disconnecting active Web Serial session...')
        onDisconnect()
        await new Promise((r) => setTimeout(r, 250))
      }

      const port = await navigator.serial
        .requestPort({
          filters: [{ usbVendorId: 0x1a86, usbProductId: 0x7523 }, { usbVendorId: 0x1a86 }],
        })
        .catch(async (err: unknown) => {
          if (err instanceof DOMException && err.name === 'NotFoundError') throw err
          return navigator.serial.requestPort()
        })

      updateStep(0, { state: 'active', progress: 0, detail: 'Connecting...' })
      await flashEsp32(port, bundle.firmwareMerged, baud, appendLog, (pct, detail) => {
        updateStep(0, { progress: pct, detail: detail ?? '' })
      })
      updateStep(0, { state: 'done', progress: 100, detail: 'Updated' })

      updateStep(1, { state: 'active', progress: 50, detail: 'Booting...' })
      await waitForEsp32Ready(port, appendLog)
      updateStep(1, { state: 'done', progress: 100, detail: 'Console ready' })

      updateStep(2, { state: 'active', progress: 0, detail: `Uploading ${romChecks.length} ROMs...` })
      const readyRoms = romChecks.map((r) => ({ name: r.rom.file, data: r.data! }))
      await uploadRoms(port, readyRoms, appendLog, (pct, detail) => {
        updateStep(2, { progress: pct, detail: detail ?? '' })
      })
      updateStep(2, { state: 'done', progress: 100, detail: `${readyRoms.length} ROMs verified` })

      updateStep(3, { state: 'active', progress: 0, detail: sramOnly ? 'Loading SRAM...' : 'Programming SOM Flash...' })
      await flashFpga(port, bundle.bitstream, sramOnly, appendLog, (pct, detail) => {
        updateStep(3, { progress: pct, detail: detail ?? '' })
      })
      if (!sramOnly) {
        await markFlashDoneAndRestart(port, appendLog)
      }
      updateStep(3, { state: 'done', progress: 100, detail: 'Verified' })

      appendLog(`FLASHING COMPLETE! Quercetin //e is now running profile '${bundle.manifest.profile}'.`)
      setDone(true)
      onFlashed?.()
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
    <div className="config-stack">
      {/* Current board version */}
      <div className="config-card profile-banner">
        <div style={{ display: 'flex', alignItems: 'center', gap: '8px', flexWrap: 'wrap' }}>
          <span style={{ fontWeight: 600, color: 'var(--ink)' }}>Installed Firmware:</span>
          <code style={{ color: '#a3be8c', fontSize: '11px' }}>
            {connected ? currentVersion ?? 'Loading…' : 'Not connected'}
          </code>
          {currentProfile && (
            <span style={{ background: '#2ea043', color: '#fff', padding: '1px 7px', borderRadius: '10px', fontWeight: 'bold', fontSize: '10px' }}>
              {currentProfile}
            </span>
          )}
          {chip && (
            <span style={{ color: '#888', marginLeft: 'auto', fontSize: '10px' }}>{chip}</span>
          )}
        </div>
      </div>

      {/* Update method: auto-selected from current connection, with manual override */}
      <div className="config-card">
        <div className="config-card-title" style={{ color: 'var(--ink)' }}>
          Update Method
        </div>
        <div style={{ display: 'flex', gap: '8px', flexWrap: 'wrap' }}>
          <button
            type="button"
            className={`btn-disk-action${transport === 'usb' ? '' : ' secondary'}`}
            disabled={flashing || !canSerial}
            onClick={() => {
              setTransport('usb')
              setUserPickedTransport(true)
            }}
          >
            USB-C (Web Serial){serialConnected ? ' · Active' : ''}
          </button>
          <button
            type="button"
            className={`btn-disk-action${transport === 'web' ? '' : ' secondary'}`}
            disabled={flashing || !connected || serialConnected}
            onClick={() => {
              setTransport('web')
              setUserPickedTransport(true)
            }}
            title={serialConnected ? 'Connected over USB-C; switch to Wi-Fi to use HTTP OTA' : undefined}
          >
            Wi-Fi / Web (HTTP OTA){connected && !serialConnected ? ' · Active' : ''}
          </button>
        </div>
        {transport === 'web' && (
          <div style={{ marginTop: '8px', padding: '6px 8px', borderRadius: '4px', background: '#261e12', border: '1px solid #5c4620', color: '#ebcb8b', fontSize: '11px' }}>
            Wi-Fi / Web updates take longer than USB-C (especially FPGA flash programming). Keep this tab open and do not power off the board.
          </div>
        )}
        {transport === 'usb' && !canSerial && (
          <div style={{ marginTop: '8px', padding: '6px 8px', borderRadius: '4px', background: '#261e12', border: '1px solid #5c4620', color: '#ebcb8b', fontSize: '11px' }}>
            <strong>Web Serial unavailable here.</strong> Browser USB flashing requires desktop <strong>Chrome / Edge</strong> over <strong>HTTPS</strong> or <code>localhost</code>. Use <strong>Wi-Fi / Web (HTTP OTA)</strong> or CLI:
            <pre className="config-cmd" style={{ marginTop: '6px' }}>
              .\Tools\flash_bundle.ps1 -Bundle Release\Bundles\q2e_bundle_core.zip
            </pre>
          </div>
        )}
      </div>

      {/* Step 1: Bundle zip */}
      <div className="config-card">
        <div className="config-card-title" style={{ display: 'flex', justifyContent: 'space-between', color: 'var(--ink)' }}>
          <span>1. Machine Firmware Bundle (.zip)</span>
          {bundle && <span style={{ color: '#a3be8c', fontWeight: 600 }}>CRC Verified</span>}
        </div>
        <div
          onDragOver={(e) => e.preventDefault()}
          onDrop={(e) => {
            e.preventDefault()
            const f = e.dataTransfer.files?.[0]
            if (f) void handleBundleFile(f)
          }}
          onClick={() => !flashing && bundleInputRef.current?.click()}
          style={{
            border: `1px dashed ${bundle ? '#2ea043' : '#554e41'}`,
            borderRadius: '4px',
            padding: '10px',
            background: '#141210',
            cursor: flashing ? 'default' : 'pointer',
            textAlign: 'center',
            color: '#ccc',
          }}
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
            <span>Verifying bundle checksums…</span>
          ) : bundle ? (
            <div style={{ display: 'flex', flexDirection: 'column', gap: '3px', textAlign: 'left' }}>
              <strong style={{ color: '#eceff4' }}>{bundle.fileName}</strong>
              <span style={{ color: '#a3be8c' }}>
                Profile: <code>{bundle.manifest.profile}</code>
                {bundle.manifest.custom ? (bundle.manifest.base ? ` (custom, base: ${bundle.manifest.base})` : ' (custom)') : ' (factory)'}
                {bundle.manifest.debugger ? ' · DBG' : ''}
                {bundle.manifest.rom_set ? ` · ROM ${bundle.manifest.rom_set}` : ''} · Commit{' '}
                <code>{bundle.manifest.git_commit ?? 'unknown'}</code>
              </span>
              {bundle.manifest.description && (
                <span style={{ color: '#888', fontSize: '10px' }}>{bundle.manifest.description}</span>
              )}
            </div>
          ) : (
            <span>Drop <code>q2e_bundle_&lt;profile&gt;.zip</code> here or click to select</span>
          )}
        </div>
        {bundleError && (
          <div style={{ color: 'var(--err)', marginTop: '6px' }}>{bundleError}</div>
        )}
      </div>

      {/* Step 2: Apple //e ROMs (persisted in browser IndexedDB) */}
      <div className="config-card">
        <div className="config-card-title" style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', color: 'var(--ink)', flexWrap: 'wrap', gap: '6px' }}>
          <span>
            2. Apple //e ROM Folder
            {bundle ? ` (${romChecks.filter((r) => r.status === 'ok').length}/${romChecks.length})` : ''}
          </span>
          <div style={{ display: 'flex', gap: '6px', flexWrap: 'wrap' }}>
            <button
              type="button"
              className="btn-screen-action"
              disabled={flashing}
              onClick={() => romFolderInputRef.current?.click()}
            >
              Select ROM Folder
            </button>
            <button
              type="button"
              className="btn-screen-action"
              disabled={flashing}
              onClick={() => romFilesInputRef.current?.click()}
            >
              Add Files
            </button>
            {romFiles.size > 0 && (
              <button
                type="button"
                className="btn-screen-action"
                disabled={flashing}
                onClick={() => void handleClearRoms()}
                title="Clear saved ROM files from browser storage"
              >
                Clear ({romFiles.size})
              </button>
            )}
          </div>
        </div>
        <div style={{ fontSize: '11px', color: romFiles.size > 0 ? '#a3be8c' : '#888', marginBottom: bundle ? '8px' : 0 }}>
          {romFiles.size > 0
            ? `${romFiles.size} ROM file(s) saved in browser — automatically reused when switching profiles.`
            : 'Select your ROMs folder once (e.g. Machine/ROMs); it is saved in your browser for future profile switches.'}
        </div>
        <input
          ref={romFilesInputRef}
          type="file"
          multiple
          accept=".hex,.bin,.rom"
          hidden
          onChange={(e) => {
            if (e.target.files?.length) void handleRomFileList(e.target.files)
            e.target.value = ''
          }}
        />
        <input
          ref={romFolderInputRef}
          type="file"
          // @ts-expect-error webkitdirectory is non-standard but supported in Chromium
          webkitdirectory=""
          hidden
          onChange={(e) => {
            if (e.target.files?.length) void handleRomFileList(e.target.files)
            e.target.value = ''
          }}
        />
        {bundle && (
          <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(210px, 1fr))', gap: '4px' }}>
            {romChecks.map((r) => (
              <div
                key={r.rom.file}
                style={{
                  display: 'flex',
                  justifyContent: 'space-between',
                  padding: '4px 7px',
                  borderRadius: '4px',
                  background: '#141210',
                  border: `1px solid ${r.status === 'ok' ? '#1d4027' : r.status === 'error' ? '#5c2626' : '#2d2a24'}`,
                }}
              >
                <span style={{ color: '#eceff4' }}>{r.rom.file}</span>
                <span style={{ color: r.status === 'ok' ? '#a3be8c' : r.status === 'error' ? 'var(--err)' : '#888' }}>
                  {r.status === 'ok' ? '✔ OK' : r.status === 'error' ? '✖ CRC' : 'Missing'}
                </span>
              </div>
            ))}
          </div>
        )}
      </div>

      {/* Step 3: Flash */}
      <div className="config-card">
        <div className="config-card-title" style={{ color: 'var(--ink)' }}>
          {transport === 'web' ? '3. Flash Over Wi-Fi / Web (HTTP OTA)' : '3. Flash Over USB-C'}
        </div>
        {bundle && (flashing || done) && (
          <div
            style={{
              marginBottom: '8px',
              padding: '6px 9px',
              borderRadius: '4px',
              background: done ? '#15251a' : '#261e12',
              border: `1px solid ${done ? '#2ea043' : '#5c4620'}`,
              color: done ? '#a3be8c' : '#ebcb8b',
              fontSize: '11px',
              display: 'flex',
              flexDirection: 'column',
              gap: '2px',
            }}
          >
            <div>
              <strong>{done ? 'Updated Profile:' : 'Updating Profile:'}</strong>{' '}
              <code>{currentProfile ?? 'unknown'}</code> → <code>{bundle.manifest.profile}</code>
              {bundle.manifest.git_commit && (
                <span style={{ color: '#888', marginLeft: '8px' }}>({bundle.manifest.git_commit})</span>
              )}
            </div>
            {bundle.manifest.description && (
              <div style={{ color: '#bbb', fontSize: '10px' }}>{bundle.manifest.description}</div>
            )}
          </div>
        )}
        {transport === 'web' && webOtaUnsupported && (
          <div style={{ marginBottom: '8px', padding: '7px 9px', borderRadius: '4px', background: '#2d1a1a', border: '1px solid #6b2d2d', color: '#f38ba8', fontSize: '11px' }}>
            <strong>Wi-Fi OTA not supported by running firmware.</strong> This board is running an older firmware without HTTP OTA endpoints (<code>/api/update/*</code>). Please update once over <strong>USB-C</strong> first; after that, Wi-Fi / Web updates will work.
          </div>
        )}
        <div style={{ display: 'flex', alignItems: 'center', gap: '12px', flexWrap: 'wrap', marginBottom: '8px' }}>
          {transport === 'usb' && (
            <label style={{ display: 'inline-flex', alignItems: 'center', gap: '6px', color: '#ccc' }}>
              Baud:
              <select
                value={baud}
                disabled={flashing}
                onChange={(e) => setBaud(Number(e.target.value))}
                style={{ background: '#141210', color: 'var(--ink)', border: '1px solid #554e41', borderRadius: '4px', padding: '3px 6px', fontSize: '11px' }}
              >
                <option value={921600}>921600</option>
                <option value={460800}>460800</option>
                <option value={115200}>115200</option>
              </select>
            </label>
          )}
          <label style={{ display: 'inline-flex', alignItems: 'center', gap: '6px', color: '#ccc', cursor: flashing ? 'default' : 'pointer' }}>
            <input
              type="checkbox"
              checked={sramOnly}
              disabled={flashing}
              onChange={(e) => setSramOnly(e.target.checked)}
            />
            FPGA SRAM only (volatile)
          </label>
          <button
            type="button"
            className="btn-disk-action"
            disabled={
              flashing ||
              !bundle ||
              !allRomsOk ||
              (transport === 'usb' ? !canSerial : !connected || webOtaUnsupported)
            }
            onClick={() => void startFlash()}
            style={{ marginLeft: 'auto' }}
          >
            {flashing
              ? 'Flashing…'
              : transport === 'web'
                ? 'Update Over Wi-Fi'
                : serialConnected
                  ? 'Disconnect & Flash Bundle'
                  : 'Flash Bundle'}
          </button>
        </div>

        {(flashing || done || flashError) && (
          <div style={{ display: 'flex', flexDirection: 'column', gap: '4px', marginTop: '6px' }}>
            {steps.map((s) => (
              <div
                key={s.label}
                style={{
                  display: 'flex',
                  alignItems: 'center',
                  justifyContent: 'space-between',
                  padding: '4px 8px',
                  borderRadius: '4px',
                  background: '#141210',
                  border: `1px solid ${s.state === 'done' ? '#1d4027' : s.state === 'error' ? '#5c2626' : s.state === 'active' ? '#5c4620' : '#2d2a24'}`,
                }}
              >
                <span style={{ color: s.state === 'done' ? '#a3be8c' : s.state === 'error' ? 'var(--err)' : s.state === 'active' ? '#ebcb8b' : '#888' }}>
                  {s.label}
                </span>
                <span style={{ color: '#aaa', fontSize: '10px' }}>
                  {s.detail || (s.state === 'pending' ? 'Waiting' : `${s.progress}%`)}
                </span>
              </div>
            ))}
          </div>
        )}

        {done && (
          <div style={{ marginTop: '8px', padding: '10px', borderRadius: '4px', background: '#14261a', border: '1px solid #2ea043', color: '#a3be8c', fontSize: '12px' }}>
            <strong>FLASHING COMPLETE!</strong> Profile <code>{bundle?.manifest.profile}</code> is now installed.
            {!sramOnly && ' Machine settings & drives were reset to profile defaults (5s confirmation shown on HDMI).'}
          </div>
        )}

        {logs.length > 0 && (
          <pre ref={logRef} className="config-cmd" style={{ maxHeight: '140px', overflowY: 'auto', marginTop: '8px', whiteSpace: 'pre-wrap' }}>
            {logs.join('\n')}
          </pre>
        )}
      </div>
    </div>
  )
}
