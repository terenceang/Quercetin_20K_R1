import { useCallback, useEffect, useMemo, useRef, useState } from 'react'

const BUILDER_URL = 'http://127.0.0.1:8765'
const FACTORY_PRESETS = ['core', 'cpm', 'diagnostic', 'gaming', 'gui', 'pcpi'] as const
const DRIVE_KEYS = ['s6d1', 's6d2', 's7d1', 's7d2'] as const
const VIDEO_MODES = ['off', 'color_tv', 'green', 'amber', 'white'] as const
const SCANLINE_MODES = [0, 25, 50, 75] as const
const RAMWORKS_SIZES = ['64KB', '256KB', '512KB', '1MB', '4MB', '8MB', '16MB'] as const
const CLOCK_OPTIONS = [
  { id: 'nsc', label: 'No-Slot Clock (NSC)' },
  { id: 'thunderclock', label: 'ThunderClock Plus' },
  { id: 'prodos_clk_patch', label: 'ProDOS Clock Patch' },
  { id: 'none', label: 'No Clock' },
] as const
const ROM_SETS = ['enhanced', 'enhanced-uk', 'enhanced-de', 'original', 'original-uk', 'original-de'] as const

const EXPANSION_CARDS = [
  { id: 'none', label: '(Empty)' },
  { id: 'ssc', label: 'Super Serial Card' },
  { id: 'mouse', label: 'AppleMouse //' },
  { id: 'thunderclock', label: 'ThunderClock Plus' },
  { id: 'mockingboard', label: 'Mockingboard C' },
  { id: 'softcard', label: 'Z-80 SoftCard' },
  { id: 'pcpi', label: 'PCPI Appli-Card' },
  { id: 'disk2', label: 'Disk II Floppy' },
  { id: 'diag', label: 'Diagnostic Card' },
  { id: 'grappler', label: 'Grappler+ Printer' },
] as const

export interface ProfileJson {
  name: string
  description: string
  base?: string
  debugger?: boolean
  clock: string
  rom_set?: string
  slots: Record<string, string>
  drives: Record<string, string>
  settings: {
    video: string
    scanlines: number
    speed: number
    ramworks: string
  }
}

export interface ToolchainInfo {
  can_build_rtl: boolean
  can_build_fw: boolean
  mode: 'full' | 'firmware_only' | 'runtime_only'
  gowin?: string | null
  pio?: string | null
  connected: boolean
}

interface BuildStep {
  id: string
  label: string
  state: 'pending' | 'active' | 'done' | 'error'
  detail: string
}

interface BuildJobStatus {
  id: string
  profile: string
  state: 'running' | 'done' | 'error' | 'cancelled'
  error: string
  progress: number
  elapsed_s: number
  steps: BuildStep[]
  bundle_ready: boolean
}

interface Props {
  connected: boolean
  call: (method: string, path: string, body?: unknown) => Promise<Response>
  activeProfile: {
    profile: string
    description?: string
    base?: string
    custom?: boolean
    debugger?: boolean
    modified?: boolean
    motherboard?: { ramworks?: string; clock?: string; rom_set?: string; rom_staged?: boolean }
    slots?: Record<string, string>
  } | null
  liveConfig: {
    video?: string
    scanlines?: number
    speed?: number
    ramworks?: string
  } | null
  onChanged?: () => void
  onFlashBuiltBundle?: (file: File) => void
}

// SSOT: import factory presets directly from Machine/Profiles/*.json at build time.
const rawPresets = import.meta.glob('../../../../Machine/Profiles/*.json', {
  eager: true,
  import: 'default',
}) as Record<string, ProfileJson>

const PRESET_TEMPLATES: Record<string, ProfileJson> = Object.fromEntries(
  Object.values(rawPresets)
    .filter((p) => p && typeof p.name === 'string')
    .map((p) => [
      p.name,
      {
        ...p,
        clock: p.clock ?? 'nsc',
        rom_set: p.rom_set ?? 'enhanced',
        drives: { s6d1: '', s6d2: '', s7d1: '', s7d2: '', ...(p.drives ?? {}) },
        settings: {
          video: p.settings?.video ?? 'off',
          scanlines: p.settings?.scanlines ?? 0,
          speed: p.settings?.speed ?? 0,
          ramworks: p.settings?.ramworks ?? '16MB',
        },
      },
    ]),
)

function slotDisplayToId(raw?: string): string {
  const s = (raw ?? '').toLowerCase()
  if (!s || s.includes('empty') || s === 'none') return 'none'
  if (s.includes('ramworks')) return 'ramworks'
  if (s.includes('serial') || s === 'ssc') return 'ssc'
  if (s.includes('mouse')) return 'mouse'
  if (s.includes('thunder')) return 'thunderclock'
  if (s.includes('mocking')) return 'mockingboard'
  if (s.includes('softcard') || s.includes('z-80')) return 'softcard'
  if (s.includes('disk')) return 'disk2'
  if (s.includes('prodos') || s.includes('hd')) return 'prodos_hd'
  if (s.includes('diag')) return 'diag'
  if (s.includes('grappler')) return 'grappler'
  return 'none'
}

function speedToIdx(spd?: number | string): number {
  if (typeof spd === 'number') return spd >= 0 && spd <= 2 ? spd : 0
  if (spd === '3.58') return 1
  if (spd === '7.16') return 2
  return 0
}

export function ProfileManager({
  connected,
  call,
  activeProfile,
  liveConfig,
  onChanged,
  onFlashBuiltBundle,
}: Props) {
  const [tc, setTc] = useState<ToolchainInfo>({
    can_build_rtl: false,
    can_build_fw: false,
    mode: 'runtime_only',
    connected: false,
  })
  const [customProfiles, setCustomProfiles] = useState<ProfileJson[]>([])
  const [diskLibrary, setDiskLibrary] = useState<string[]>([])
  const [currentDrives, setCurrentDrives] = useState<Record<string, string>>({
    s6d1: '', s6d2: '', s7d1: '', s7d2: '',
  })
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<string | null>(null)
  const [errMsg, setErrMsg] = useState<string | null>(null)

  // Editor state
  const [editorOpen, setEditorOpen] = useState(false)
  const [copySource, setCopySource] = useState<string>('__current__')
  const [draft, setDraft] = useState<ProfileJson>(PRESET_TEMPLATES.core)

  // Build modal state
  const [buildJob, setBuildJob] = useState<BuildJobStatus | null>(null)
  const [buildLogs, setBuildLogs] = useState<string[]>([])
  const buildDialogRef = useRef<HTMLDialogElement>(null)
  const buildLogRef = useRef<HTMLPreElement>(null)
  const sseRef = useRef<EventSource | null>(null)

  const probeBuilder = useCallback(async () => {
    try {
      const r = await fetch(`${BUILDER_URL}/api/builder/toolchains`, {
        signal: AbortSignal.timeout(1200),
      })
      if (r.ok) {
        const j = await r.json()
        setTc({
          can_build_rtl: Boolean(j.can_build_rtl),
          can_build_fw: Boolean(j.can_build_fw),
          mode: j.mode ?? 'runtime_only',
          gowin: j.gowin,
          pio: j.pio,
          connected: true,
        })
        return true
      }
    } catch {
      // local build server not running
    }
    setTc({ can_build_rtl: false, can_build_fw: false, mode: 'runtime_only', connected: false })
    return false
  }, [])

  const loadProfilesAndDisks = useCallback(async () => {
    const merged = new Map<string, ProfileJson>()
    // 1. Load custom profiles from board SD card
    if (connected) {
      try {
        const [pr, dr, lib] = await Promise.all([
          call('GET', '/api/profiles'),
          call('GET', '/api/disks'),
          call('GET', '/api/disks/library'),
        ])
        if (pr.ok) {
          const j = await pr.json()
          for (const item of j.custom ?? []) {
            if (item?.name) merged.set(item.name, item)
          }
        }
        if (dr.ok) {
          const dj = await dr.json()
          const cur: Record<string, string> = { s6d1: '', s6d2: '', s7d1: '', s7d2: '' }
          for (const k of DRIVE_KEYS) {
            const p = dj[k]?.mounted ? String(dj[k]?.path ?? '') : ''
            cur[k] = p ? p.split('/').pop() ?? p : ''
          }
          setCurrentDrives(cur)
        }
        if (lib.ok) {
          const lj = await lib.json()
          const names: string[] = Array.isArray(lj)
            ? lj.map((x: { name?: string } | string) => (typeof x === 'string' ? x : x.name ?? '')).filter(Boolean)
            : Array.isArray(lj?.files)
              ? lj.files.map((x: { name?: string } | string) => (typeof x === 'string' ? x : x.name ?? '')).filter(Boolean)
              : []
          setDiskLibrary(names)
        }
      } catch {
        // ignore if board disconnected
      }
    }
    // 2. Also load custom profiles from local PC builder if running
    try {
      const r = await fetch(`${BUILDER_URL}/api/builder/profiles`, { signal: AbortSignal.timeout(1200) })
      if (r.ok) {
        const j = await r.json()
        for (const item of j.profiles ?? []) {
          if (!item.factory && item.profile?.name && !merged.has(item.profile.name)) {
            merged.set(item.profile.name, item.profile)
          }
        }
      }
    } catch {
      // ignore
    }
    setCustomProfiles(Array.from(merged.values()).sort((a, b) => a.name.localeCompare(b.name)))
  }, [connected, call])

  useEffect(() => {
    void probeBuilder()
    void loadProfilesAndDisks()
  }, [probeBuilder, loadProfilesAndDisks])

  useEffect(() => {
    const dlg = buildDialogRef.current
    if (!dlg) return
    if (buildJob && !dlg.open) dlg.showModal()
    if (!buildJob && dlg.open) dlg.close()
  }, [buildJob])

  useEffect(() => {
    return () => {
      sseRef.current?.close()
    }
  }, [])

  const snapshotCurrentBoard = useCallback((): ProfileJson => {
    const slots: Record<string, string> = {}
    for (let s = 1; s <= 7; s++) {
      slots[String(s)] = slotDisplayToId(activeProfile?.slots?.[String(s)])
    }
    if (!slots['3'] || slots['3'] === 'none') slots['3'] = 'ramworks'
    return {
      name: '',
      description: `Custom profile based on ${activeProfile?.profile ?? 'core'}`,
      base: activeProfile?.base || activeProfile?.profile || 'core',
      debugger: Boolean(activeProfile?.debugger),
      clock: activeProfile?.motherboard?.clock ?? 'nsc',
      rom_set: activeProfile?.motherboard?.rom_set ?? 'enhanced',
      slots,
      drives: { ...currentDrives },
      settings: {
        video: liveConfig?.video ?? 'off',
        scanlines: liveConfig?.scanlines ?? 0,
        speed: speedToIdx(liveConfig?.speed),
        ramworks: liveConfig?.ramworks ?? activeProfile?.motherboard?.ramworks ?? '16MB',
      },
    }
  }, [activeProfile, liveConfig, currentDrives])

  const openCreateEditor = () => {
    setErrMsg(null)
    setMsg(null)
    setCopySource('__current__')
    setDraft(snapshotCurrentBoard())
    setEditorOpen(true)
  }

  const handleCopySourceChange = (src: string) => {
    setCopySource(src)
    const keepName = draft.name
    if (src === '__current__') {
      setDraft({ ...snapshotCurrentBoard(), name: keepName })
      return
    }
    const preset = PRESET_TEMPLATES[src] ?? customProfiles.find((p) => p.name === src)
    if (!preset) return
    const cur = snapshotCurrentBoard()
    setDraft({
      ...preset,
      name: keepName,
      base: FACTORY_PRESETS.includes(src as (typeof FACTORY_PRESETS)[number]) ? src : preset.base ?? src,
      // When no FPGA build tools are available, keep hardware slots/clock/debugger locked to the running FPGA
      slots: tc.can_build_rtl ? { ...preset.slots } : cur.slots,
      clock: tc.can_build_rtl ? preset.clock : cur.clock,
      debugger: tc.can_build_rtl ? Boolean(preset.debugger) : cur.debugger,
      drives: { s6d1: '', s6d2: '', s7d1: '', s7d2: '', ...(preset.drives ?? {}) },
      settings: { ...preset.settings },
    })
  }

  const nameError = useMemo(() => {
    const n = draft.name.trim()
    if (!n) return 'Enter a profile name'
    if (!/^[A-Za-z0-9_-]+$/.test(n)) return 'Letters, digits, "_" and "-" only'
    if (FACTORY_PRESETS.includes(n.toLowerCase() as (typeof FACTORY_PRESETS)[number])) {
      return `'${n}' is a read-only factory preset — choose a custom name`
    }
    return null
  }, [draft.name])

  const saveDraft = async (): Promise<ProfileJson | null> => {
    if (nameError) {
      setErrMsg(nameError)
      return null
    }
    setBusy(true)
    setErrMsg(null)
    setMsg(null)
    const payload: ProfileJson = {
      ...draft,
      name: draft.name.trim(),
      description: draft.description.trim() || `Custom profile ${draft.name.trim()}`,
    }
    try {
      if (connected) {
        const r = await call('POST', '/api/profiles', payload)
        if (!r.ok) {
          const j = await r.json().catch(() => ({}))
          throw new Error(j.message ?? `Board returned HTTP ${r.status}`)
        }
      }
      if (tc.connected) {
        const r = await fetch(`${BUILDER_URL}/api/builder/profiles`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(payload),
        })
        if (!r.ok) {
          const j = await r.json().catch(() => ({}))
          throw new Error(j.error ?? `Local builder returned HTTP ${r.status}`)
        }
      }
      setMsg(`Saved custom profile '${payload.name}'.`)
      setEditorOpen(false)
      await loadProfilesAndDisks()
      return payload
    } catch (e) {
      setErrMsg(e instanceof Error ? e.message : String(e))
      return null
    } finally {
      setBusy(false)
    }
  }

  const applyCustomProfile = async (name: string) => {
    setBusy(true)
    setErrMsg(null)
    setMsg(null)
    try {
      const r = await call('POST', '/api/profiles/apply', { name })
      if (!r.ok) {
        const j = await r.json().catch(() => ({}))
        throw new Error(j.message ?? `HTTP ${r.status}`)
      }
      setMsg(`Applied profile '${name}' (settings & drives updated).`)
      onChanged?.()
    } catch (e) {
      setErrMsg(e instanceof Error ? e.message : String(e))
    } finally {
      setBusy(false)
    }
  }

  const deleteCustomProfile = async (name: string) => {
    setBusy(true)
    setErrMsg(null)
    setMsg(null)
    try {
      const r = await call('DELETE', `/api/profiles?name=${encodeURIComponent(name)}`)
      if (!r.ok) {
        const j = await r.json().catch(() => ({}))
        throw new Error(j.message ?? `HTTP ${r.status}`)
      }
      setMsg(`Deleted custom profile '${name}'.`)
      await loadProfilesAndDisks()
    } catch (e) {
      setErrMsg(e instanceof Error ? e.message : String(e))
    } finally {
      setBusy(false)
    }
  }

  const resetToDefaults = async (includeDrives: boolean) => {
    setBusy(true)
    setErrMsg(null)
    setMsg(null)
    try {
      const r = await call('POST', '/api/config/reset', { drives: includeDrives })
      if (!r.ok) {
        const j = await r.json().catch(() => ({}))
        throw new Error(j.message ?? `HTTP ${r.status}`)
      }
      setMsg(`Reset ${includeDrives ? 'settings & drives' : 'machine settings'} to '${activeProfile?.profile}' defaults.`)
      onChanged?.()
    } catch (e) {
      setErrMsg(e instanceof Error ? e.message : String(e))
    } finally {
      setBusy(false)
    }
  }

  const downloadProfileJson = (p: ProfileJson) => {
    const blob = new Blob([JSON.stringify(p, null, 2) + '\n'], { type: 'application/json' })
    const a = document.createElement('a')
    a.href = URL.createObjectURL(blob)
    a.download = `${p.name}.json`
    a.click()
    URL.revokeObjectURL(a.href)
  }

  const startBuild = async (profileName: string, skipRtl = false) => {
    setErrMsg(null)
    setBuildLogs([])
    try {
      const r = await fetch(`${BUILDER_URL}/api/builder/build`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ profile: profileName, skip_rtl: skipRtl }),
      })
      const j = await r.json()
      if (!r.ok) {
        throw new Error(j.error ?? `Build server returned HTTP ${r.status}`)
      }
      setBuildJob(j.status)
      sseRef.current?.close()
      const es = new EventSource(`${BUILDER_URL}/api/builder/build/${j.job_id}/events`)
      sseRef.current = es
      es.addEventListener('status', (ev) => {
        const snap: BuildJobStatus = JSON.parse((ev as MessageEvent).data)
        setBuildJob(snap)
        if (snap.state !== 'running') es.close()
      })
      es.addEventListener('log', (ev) => {
        const { line } = JSON.parse((ev as MessageEvent).data)
        setBuildLogs((prev) => [...prev.slice(-300), line])
        requestAnimationFrame(() => {
          if (buildLogRef.current) buildLogRef.current.scrollTop = buildLogRef.current.scrollHeight
        })
      })
      es.onerror = () => {
        es.close()
      }
    } catch (e) {
      setErrMsg(e instanceof Error ? e.message : String(e))
    }
  }

  const cancelBuild = async () => {
    if (!buildJob) return
    await fetch(`${BUILDER_URL}/api/builder/build/${buildJob.id}/cancel`, { method: 'POST' }).catch(() => {})
  }

  const flashBuiltBundle = async (profileName: string) => {
    try {
      const r = await fetch(`${BUILDER_URL}/api/builder/bundle/${encodeURIComponent(profileName)}`)
      if (!r.ok) throw new Error(`Could not fetch bundle (HTTP ${r.status})`)
      const blob = await r.blob()
      const file = new File([blob], `q2e_bundle_${profileName}.zip`, { type: 'application/zip' })
      setBuildJob(null)
      onFlashBuiltBundle?.(file)
    } catch (e) {
      setErrMsg(e instanceof Error ? e.message : String(e))
    }
  }

  return (
    <div className="config-card">
      <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: '8px', flexWrap: 'wrap', marginBottom: '8px' }}>
        <div className="config-card-title" style={{ margin: 0, color: 'var(--ink)' }}>
          Custom Profiles &amp; Bundle Builder
        </div>
        <div style={{ display: 'flex', gap: '6px', flexWrap: 'wrap' }}>
          <button
            type="button"
            className="btn-disk-action"
            disabled={busy || !connected}
            onClick={openCreateEditor}
          >
            + Create New Profile
          </button>
          <button
            type="button"
            className="btn-disk-action secondary"
            disabled={busy || !connected}
            onClick={() => void resetToDefaults(false)}
            title="Restore video, scanlines, audio, CPU speed, and RamWorks to this profile's defaults"
          >
            Reset Settings
          </button>
        </div>
      </div>

      {/* Toolchain capability banner */}
      <div
        style={{
          padding: '6px 8px',
          borderRadius: '4px',
          marginBottom: '8px',
          fontSize: '11px',
          background: tc.can_build_rtl && tc.can_build_fw ? '#14261a' : '#261e12',
          border: `1px solid ${tc.can_build_rtl && tc.can_build_fw ? '#2ea043' : '#5c4620'}`,
          color: tc.can_build_rtl && tc.can_build_fw ? '#a3be8c' : '#ebcb8b',
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          gap: '8px',
          flexWrap: 'wrap',
        }}
      >
        <span>
          {tc.can_build_rtl && tc.can_build_fw
            ? 'Local Build Server: Gowin EDA + PlatformIO ready (full slot & bundle builds enabled).'
            : tc.can_build_fw
              ? 'Local Build Server: PlatformIO only — no Gowin EDA, so hardware slots cannot be changed (needs new .fs).'
              : 'No local build tools detected — hardware slots are locked (needs Gowin EDA for a new .fs). Run `python Tools/profile_builder_server.py` on your PC to build bundles.'}
        </span>
        <button
          type="button"
          className="btn-disk-action secondary"
          style={{ padding: '2px 8px', fontSize: '10px' }}
          onClick={() => void probeBuilder()}
        >
          Recheck Tools
        </button>
      </div>

      {msg && (
        <div style={{ padding: '6px 8px', borderRadius: '4px', marginBottom: '8px', background: '#14261a', border: '1px solid #2ea043', color: '#a3be8c', fontSize: '11px' }}>
          {msg}
        </div>
      )}
      {errMsg && (
        <div style={{ padding: '6px 8px', borderRadius: '4px', marginBottom: '8px', background: '#2b1616', border: '1px solid #bf616a', color: '#f28b82', fontSize: '11px' }}>
          {errMsg}
        </div>
      )}

      {/* Create / Edit Profile Form */}
      {editorOpen && (
        <div style={{ padding: '10px', borderRadius: '4px', background: '#141210', border: '1px solid #4c453a', marginBottom: '10px', display: 'flex', flexDirection: 'column', gap: '8px' }}>
          <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: '8px' }}>
            <label style={{ fontSize: '11px', color: '#ccc' }}>
              Profile Name (custom)
              <input
                type="text"
                value={draft.name}
                placeholder="e.g. my_gaming"
                onChange={(e) => setDraft({ ...draft, name: e.target.value })}
                style={{ width: '100%', marginTop: '3px', padding: '4px 6px', background: '#1e1b18', color: '#eceff4', border: '1px solid #444', borderRadius: '3px' }}
              />
            </label>
            <label style={{ fontSize: '11px', color: '#ccc' }}>
              Copy From
              <select
                value={copySource}
                onChange={(e) => handleCopySourceChange(e.target.value)}
                style={{ width: '100%', marginTop: '3px', padding: '4px 6px', background: '#1e1b18', color: '#eceff4', border: '1px solid #444', borderRadius: '3px' }}
              >
                <option value="__current__">Current Board Settings (live)</option>
                <optgroup label="Factory Presets (Read-Only)">
                  {FACTORY_PRESETS.map((p) => (
                    <option key={p} value={p}>{p}</option>
                  ))}
                </optgroup>
                {customProfiles.length > 0 && (
                  <optgroup label="Saved Custom Profiles">
                    {customProfiles.map((p) => (
                      <option key={p.name} value={p.name}>{p.name}</option>
                    ))}
                  </optgroup>
                )}
              </select>
            </label>
          </div>

          <label style={{ fontSize: '11px', color: '#ccc' }}>
            Description
            <input
              type="text"
              value={draft.description}
              onChange={(e) => setDraft({ ...draft, description: e.target.value })}
              style={{ width: '100%', marginTop: '3px', padding: '4px 6px', background: '#1e1b18', color: '#eceff4', border: '1px solid #444', borderRadius: '3px' }}
            />
          </label>

          {/* Hardware slots (locked unless Gowin EDA is available) */}
          <div style={{ borderTop: '1px solid #2f2a24', paddingTop: '6px' }}>
            <div style={{ fontSize: '11px', fontWeight: 600, color: tc.can_build_rtl ? '#88c0d0' : '#888', marginBottom: '4px' }}>
              Hardware Slots 1–7, Clock &amp; Debugger {!tc.can_build_rtl ? '(Locked — requires Gowin EDA for new .fs)' : ''}
            </div>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(2, 1fr)', gap: '6px' }}>
              {[1, 2, 3, 4, 5, 6, 7].map((s) => (
                <label key={s} style={{ fontSize: '11px', color: '#bbb', display: 'flex', alignItems: 'center', gap: '6px' }}>
                  <span style={{ width: '24px', fontWeight: 'bold', color: '#d08c2a' }}>S{s}</span>
                  <select
                    disabled={!tc.can_build_rtl}
                    value={draft.slots[String(s)] ?? 'none'}
                    onChange={(e) => setDraft({ ...draft, slots: { ...draft.slots, [String(s)]: e.target.value } })}
                    style={{ flex: 1, padding: '3px 5px', background: '#1e1b18', color: '#eceff4', border: '1px solid #444', borderRadius: '3px', opacity: tc.can_build_rtl ? 1 : 0.6 }}
                  >
                    {EXPANSION_CARDS.map((c) => (
                      <option key={c.id} value={c.id}>{c.label}</option>
                    ))}
                    {s === 3 && <option value="ramworks">RamWorks III (Aux)</option>}
                    {s === 7 && <option value="prodos_hd">ProDOS Hard Disk</option>}
                  </select>
                </label>
              ))}
              <label style={{ fontSize: '11px', color: '#bbb', display: 'flex', alignItems: 'center', gap: '6px' }}>
                <span style={{ width: '24px', fontWeight: 'bold', color: '#a3be8c' }}>CK</span>
                <select
                  disabled={!tc.can_build_rtl}
                  value={draft.clock}
                  onChange={(e) => setDraft({ ...draft, clock: e.target.value })}
                  style={{ flex: 1, padding: '3px 5px', background: '#1e1b18', color: '#eceff4', border: '1px solid #444', borderRadius: '3px', opacity: tc.can_build_rtl ? 1 : 0.6 }}
                >
                  {CLOCK_OPTIONS.map((c) => (
                    <option key={c.id} value={c.id}>{c.label}</option>
                  ))}
                </select>
              </label>
            </div>
            <div style={{ display: 'flex', gap: '12px', alignItems: 'center', marginTop: '6px', flexWrap: 'wrap' }}>
              <label style={{ fontSize: '11px', color: '#bbb', display: 'inline-flex', alignItems: 'center', gap: '5px' }}>
                <input
                  type="checkbox"
                  disabled={!tc.can_build_rtl}
                  checked={Boolean(draft.debugger)}
                  onChange={(e) => setDraft({ ...draft, debugger: e.target.checked })}
                />
                Hardware Debugger (DBG)
              </label>
              <label style={{ fontSize: '11px', color: '#bbb', display: 'inline-flex', alignItems: 'center', gap: '5px' }}>
                ROM Set:
                <select
                  disabled={!tc.can_build_fw}
                  value={draft.rom_set ?? 'enhanced'}
                  onChange={(e) => setDraft({ ...draft, rom_set: e.target.value })}
                  style={{ padding: '2px 5px', background: '#1e1b18', color: '#eceff4', border: '1px solid #444', borderRadius: '3px', opacity: tc.can_build_fw ? 1 : 0.6 }}
                >
                  {ROM_SETS.map((r) => (
                    <option key={r} value={r}>{r}</option>
                  ))}
                </select>
              </label>
            </div>
          </div>

          {/* Runtime Settings (always editable) */}
          <div style={{ borderTop: '1px solid #2f2a24', paddingTop: '6px' }}>
            <div style={{ fontSize: '11px', fontWeight: 600, color: '#a3be8c', marginBottom: '4px' }}>
              Starting Runtime Settings
            </div>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(4, 1fr)', gap: '6px' }}>
              <label style={{ fontSize: '10px', color: '#bbb' }}>
                Video
                <select
                  value={draft.settings.video}
                  onChange={(e) => setDraft({ ...draft, settings: { ...draft.settings, video: e.target.value } })}
                  style={{ width: '100%', marginTop: '2px', padding: '3px', background: '#1e1b18', color: '#eceff4', border: '1px solid #444', borderRadius: '3px' }}
                >
                  {VIDEO_MODES.map((v) => <option key={v} value={v}>{v}</option>)}
                </select>
              </label>
              <label style={{ fontSize: '10px', color: '#bbb' }}>
                Scanlines
                <select
                  value={draft.settings.scanlines}
                  onChange={(e) => setDraft({ ...draft, settings: { ...draft.settings, scanlines: Number(e.target.value) } })}
                  style={{ width: '100%', marginTop: '2px', padding: '3px', background: '#1e1b18', color: '#eceff4', border: '1px solid #444', borderRadius: '3px' }}
                >
                  {SCANLINE_MODES.map((v) => <option key={v} value={v}>{v}%</option>)}
                </select>
              </label>
              <label style={{ fontSize: '10px', color: '#bbb' }}>
                CPU Speed
                <select
                  value={draft.settings.speed}
                  onChange={(e) => setDraft({ ...draft, settings: { ...draft.settings, speed: Number(e.target.value) } })}
                  style={{ width: '100%', marginTop: '2px', padding: '3px', background: '#1e1b18', color: '#eceff4', border: '1px solid #444', borderRadius: '3px' }}
                >
                  <option value={0}>1.023 MHz</option>
                  <option value={1}>3.58 MHz</option>
                  <option value={2}>7.16 MHz</option>
                </select>
              </label>
              <label style={{ fontSize: '10px', color: '#bbb' }}>
                RamWorks III
                <select
                  value={draft.settings.ramworks}
                  onChange={(e) => setDraft({ ...draft, settings: { ...draft.settings, ramworks: e.target.value } })}
                  style={{ width: '100%', marginTop: '2px', padding: '3px', background: '#1e1b18', color: '#eceff4', border: '1px solid #444', borderRadius: '3px' }}
                >
                  {RAMWORKS_SIZES.map((v) => <option key={v} value={v}>{v}</option>)}
                </select>
              </label>
            </div>
          </div>

          {/* Starting Drives (all 4 drives) */}
          <div style={{ borderTop: '1px solid #2f2a24', paddingTop: '6px' }}>
            <div style={{ fontSize: '11px', fontWeight: 600, color: '#a3be8c', marginBottom: '4px' }}>
              Starting Drives (applied on flash or profile apply)
            </div>
            <div style={{ display: 'grid', gridTemplateColumns: 'repeat(2, 1fr)', gap: '6px' }}>
              {DRIVE_KEYS.map((dk) => (
                <label key={dk} style={{ fontSize: '10px', color: '#bbb', display: 'flex', alignItems: 'center', gap: '6px' }}>
                  <span style={{ width: '36px', fontWeight: 'bold', textTransform: 'uppercase' }}>{dk}</span>
                  <select
                    value={draft.drives[dk] ?? ''}
                    onChange={(e) => setDraft({ ...draft, drives: { ...draft.drives, [dk]: e.target.value } })}
                    style={{ flex: 1, padding: '3px', background: '#1e1b18', color: '#eceff4', border: '1px solid #444', borderRadius: '3px' }}
                  >
                    <option value="">(empty)</option>
                    {dk === 's7d1' && <option value="totalreplay">totalreplay (auto-detect)</option>}
                    {diskLibrary.map((fn) => (
                      <option key={fn} value={fn}>{fn}</option>
                    ))}
                    {draft.drives[dk] && draft.drives[dk] !== 'totalreplay' && !diskLibrary.includes(draft.drives[dk]) && (
                      <option value={draft.drives[dk]}>{draft.drives[dk]}</option>
                    )}
                  </select>
                </label>
              ))}
            </div>
          </div>

          <div style={{ display: 'flex', gap: '8px', justifyContent: 'flex-end', marginTop: '4px' }}>
            <button type="button" className="btn-disk-action secondary" onClick={() => setEditorOpen(false)}>
              Cancel
            </button>
            <button
              type="button"
              className="btn-disk-action"
              disabled={busy || Boolean(nameError)}
              onClick={() => void saveDraft()}
            >
              Save Profile
            </button>
            <button
              type="button"
              className="btn-disk-action"
              disabled={busy || Boolean(nameError) || !tc.can_build_fw}
              title={!tc.can_build_fw ? 'Requires local Build Server with PlatformIO (+ Gowin EDA for slot changes)' : 'Save and build bundle .zip'}
              onClick={async () => {
                const saved = await saveDraft()
                if (saved) void startBuild(saved.name, !tc.can_build_rtl)
              }}
            >
              Save &amp; Build Bundle
            </button>
          </div>
        </div>
      )}

      {/* Saved Custom Profiles List */}
      {customProfiles.length === 0 ? (
        <div style={{ fontSize: '11px', color: '#888' }}>
          No custom profiles saved yet. Factory presets ({FACTORY_PRESETS.join(', ')}) are read-only — click <strong>+ Create New Profile</strong> to make your own.
        </div>
      ) : (
        <div style={{ display: 'flex', flexDirection: 'column', gap: '6px' }}>
          {customProfiles.map((p) => (
            <div
              key={p.name}
              style={{
                display: 'flex',
                alignItems: 'center',
                justifyContent: 'space-between',
                gap: '8px',
                padding: '6px 8px',
                borderRadius: '4px',
                background: '#181613',
                border: '1px solid #38342c',
                flexWrap: 'wrap',
              }}
            >
              <div style={{ minWidth: '140px' }}>
                <strong style={{ color: '#eceff4', fontSize: '12px' }}>{p.name}</strong>
                {p.base && <span style={{ marginLeft: '6px', fontSize: '10px', color: '#888' }}>base: {p.base}</span>}
                {p.debugger && <span style={{ marginLeft: '6px', fontSize: '10px', color: '#ff44fd', fontWeight: 600 }}>DBG</span>}
                <div style={{ fontSize: '10px', color: '#999' }}>
                  {p.settings?.video ?? 'off'} {p.settings?.scanlines ?? 0}% · {p.settings?.ramworks ?? '16MB'}
                </div>
              </div>
              <div style={{ display: 'flex', gap: '4px', flexWrap: 'wrap' }}>
                <button type="button" className="btn-disk-action" style={{ padding: '3px 8px', fontSize: '10px' }} disabled={busy || !connected} onClick={() => void applyCustomProfile(p.name)}>
                  Apply
                </button>
                <button
                  type="button"
                  className="btn-disk-action"
                  style={{ padding: '3px 8px', fontSize: '10px' }}
                  disabled={busy || !tc.can_build_fw}
                  title={!tc.can_build_fw ? 'Start python Tools/profile_builder_server.py on your PC to build bundles' : 'Build FPGA + ESP32 bundle .zip'}
                  onClick={() => void startBuild(p.name, !tc.can_build_rtl)}
                >
                  Build
                </button>
                <button
                  type="button"
                  className="btn-disk-action secondary"
                  style={{ padding: '3px 8px', fontSize: '10px' }}
                  onClick={() => {
                    setDraft({
                      ...p,
                      drives: { s6d1: '', s6d2: '', s7d1: '', s7d2: '', ...(p.drives ?? {}) },
                    })
                    setCopySource(p.name)
                    setEditorOpen(true)
                  }}
                >
                  Edit
                </button>
                <button type="button" className="btn-disk-action secondary" style={{ padding: '3px 8px', fontSize: '10px' }} onClick={() => downloadProfileJson(p)}>
                  JSON
                </button>
                <button type="button" className="btn-disk-action secondary" style={{ padding: '3px 8px', fontSize: '10px', color: '#f28b82' }} disabled={busy || !connected} onClick={() => void deleteCustomProfile(p.name)}>
                  Delete
                </button>
              </div>
            </div>
          ))}
        </div>
      )}

      {/* Build Progress Pop-up Modal */}
      <dialog
        ref={buildDialogRef}
        onCancel={(e) => {
          if (buildJob?.state === 'running') e.preventDefault()
          else setBuildJob(null)
        }}
        style={{
          background: '#1c1a17',
          color: '#eceff4',
          border: '1px solid #554e41',
          borderRadius: '8px',
          padding: '16px',
          width: 'min(560px, 92vw)',
          maxHeight: '85vh',
        }}
      >
        {buildJob && (
          <div style={{ display: 'flex', flexDirection: 'column', gap: '10px' }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <h3 style={{ margin: 0, fontSize: '14px' }}>
                Building Bundle: <code style={{ color: '#a3be8c' }}>{buildJob.profile}</code>
              </h3>
              <span style={{ fontSize: '11px', color: '#aaa' }}>
                {buildJob.progress}% · {buildJob.elapsed_s.toFixed(1)}s
              </span>
            </div>

            {/* Overall progress bar */}
            <div style={{ height: '8px', background: '#2c2822', borderRadius: '4px', overflow: 'hidden' }}>
              <div
                style={{
                  height: '100%',
                  width: `${buildJob.progress}%`,
                  background: buildJob.state === 'error' ? '#bf616a' : '#2ea043',
                  transition: 'width 0.25s ease',
                }}
              />
            </div>

            {/* 5-step checklist */}
            <div style={{ display: 'flex', flexDirection: 'column', gap: '4px', fontSize: '11px' }}>
              {buildJob.steps.map((s) => (
                <div key={s.id} style={{ display: 'flex', justifyContent: 'space-between', color: s.state === 'done' ? '#a3be8c' : s.state === 'error' ? '#f28b82' : s.state === 'active' ? '#ebcb8b' : '#777' }}>
                  <span>
                    {s.state === 'done' ? '✓ ' : s.state === 'error' ? '✗ ' : s.state === 'active' ? '▶ ' : '○ '}
                    {s.label}
                  </span>
                  <span>{s.detail}</span>
                </div>
              ))}
            </div>

            {/* Live build log */}
            <pre
              ref={buildLogRef}
              style={{
                background: '#0f0e0c',
                border: '1px solid #333',
                borderRadius: '4px',
                padding: '8px',
                height: '180px',
                overflowY: 'auto',
                fontSize: '10px',
                margin: 0,
                whiteSpace: 'pre-wrap',
                color: '#ccc',
              }}
            >
              {buildLogs.join('\n') || 'Starting build...'}
            </pre>

            {buildJob.state === 'done' && (
              <div style={{ padding: '8px', borderRadius: '4px', background: '#14261a', border: '1px solid #2ea043', color: '#a3be8c', fontSize: '12px', fontWeight: 600 }}>
                Build Complete! Bundle q2e_bundle_{buildJob.profile}.zip is ready.
              </div>
            )}
            {buildJob.state === 'error' && (
              <div style={{ padding: '8px', borderRadius: '4px', background: '#2b1616', border: '1px solid #bf616a', color: '#f28b82', fontSize: '11px' }}>
                Build Failed: {buildJob.error}
              </div>
            )}

            <div style={{ display: 'flex', justifyContent: 'flex-end', gap: '8px' }}>
              {buildJob.state === 'running' ? (
                <button type="button" className="btn-disk-action secondary" onClick={() => void cancelBuild()}>
                  Cancel Build
                </button>
              ) : (
                <>
                  {buildJob.bundle_ready && (
                    <>
                      <a
                        className="btn-disk-action secondary"
                        style={{ textDecoration: 'none' }}
                        href={`${BUILDER_URL}/api/builder/bundle/${encodeURIComponent(buildJob.profile)}`}
                        download={`q2e_bundle_${buildJob.profile}.zip`}
                      >
                        Download .zip
                      </a>
                      {onFlashBuiltBundle && (
                        <button
                          type="button"
                          className="btn-disk-action"
                          onClick={() => void flashBuiltBundle(buildJob.profile)}
                        >
                          Flash to Board Now
                        </button>
                      )}
                    </>
                  )}
                  <button type="button" className="btn-disk-action secondary" onClick={() => setBuildJob(null)}>
                    Close
                  </button>
                </>
              )}
            </div>
          </div>
        )}
      </dialog>
    </div>
  )
}
