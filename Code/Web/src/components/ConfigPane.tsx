import { useEffect, useState, useRef, useMemo } from 'react'
import type { ChangeEvent } from 'react'
import { getToken, setToken as saveApiToken } from '../api.js'
import { CONFIG_SECTIONS } from '../configSections'
import type { ConfigTab } from '../configSections'
import { ConfigSectionIcon, IconRefresh } from './Icons'
import { ProfileManager } from './ProfileManager'
import { UpdateSection } from './UpdateSection'
import { hasCard, PRESET_CARD } from '../cards.js'
import { PADDLE_CENTER, PKT_BTN_PB0, PKT_BTN_PB1, PKT_BTN_PB2 } from '../protocol.js'
import {
  clearCachedSplashBytes,
  drawSplash,
  getCachedSplashBytes,
  imageToSplash,
  normaliseSplash,
  setCachedSplashBytes,
} from '../splashArt'
import type { SplashOverlayInfo } from '../splashArt'

export interface WifiStatus {
  connected: boolean
  state?: 'connected' | 'connecting' | 'off'
  ssid: string
  saved?: string
  error?: string
  ip: string
  rssi: number
  ap_ssid?: string
  ap_ip?: string
}

export interface WifiAp {
  ssid: string
  rssi: number
  auth: number
}

export interface BoardConfig {
  chip: string
  version: string
  splash: boolean
  /** HDMI video mode the board holds (wanted). */
  video?: string
  /** HDMI scanline darkening the board holds: 0, 25, 50 or 75. */
  scanlines?: number
  /** The mode the FPGA reports, or "absent"/"unknown". */
  hdmi_video?: string
  /** The scanline level the FPGA reports (0 when absent/unknown). */
  hdmi_scanlines?: number
  drive_sound?: boolean
  analog_audio?: boolean
  hdmi_audio?: boolean
  audio_present?: boolean
  /** CPU speed the board holds: 0 = 1.023 MHz, 1 = 3.58 MHz, 2 = 7.16 MHz. */
  speed?: number
  /** Drop to 1.023 MHz while the Disk II motor runs (and for a second after). */
  slow_disk?: boolean
  /** The FPGA has the 0x49 speed register (an older image does not). */
  speed_present?: boolean
  /** At least one telemetry frame has arrived, so speed_present can be trusted. */
  speed_known?: boolean
  /** The rate the FPGA reports (0..2). */
  speed_echo?: number
  slow_disk_echo?: boolean
  /** RamWorks III memory size ("64KB".."16MB"). */
  ramworks?: string
  http_ota?: boolean
  free_heap: number
  psram_size: number
  ip: string
  auth_required?: boolean
  token?: string
}

export interface RtcStatus {
  status: string
  datetime: string
  temp_c: number
  osf: boolean
  ntp_synced: boolean
  tz?: number
}

export interface NtpStatus {
  status: string
  synced: boolean
  server: string
  epoch: number
}

export interface HostStatus {
  status: string
  power: boolean
  fault: boolean
  port?: string
  initialized?: boolean
  keyboards?: number
  mice?: number
  gamepads?: number
}

/** GET /api/splash: which artwork the next boot draws, and where it lives. */
export interface SplashInfo {
  enabled: boolean
  source: 'custom' | 'builtin' | 'fb'
  width?: number
  height?: number
  bytes: number
  max: number
  stored: number
}

interface Props {
  onClose?: () => void
  onWarmReset: () => void
  onColdBoot: () => void
  onBootPreset: (preset: string) => Promise<void>
  /** Replace the boot splash artwork (6400 bytes from splashArt.ts). HTTP only. */
  onSplashUpload: (data: Uint8Array) => Promise<void>
  /** Any route on the board, over whichever link is up (useApple). */
  call: (method: string, path: string, body?: unknown, timeoutMs?: number) => Promise<any>
  /** Base URL for direct HTTP requests (e.g. http://192.168.4.1), or '' for same-origin. */
  apiBase?: string
  connected: boolean
  overWifi: boolean
  serialConnected?: boolean
  onDisconnect?: () => void
  connState: string
  gamepadName?: string | null
  gamepadPdl0?: number
  gamepadPdl1?: number
  gamepadButtons?: number
  gamepadEnabled?: boolean
  onGamepadEnabledChange?: (enabled: boolean) => void
  /** The section the popup opens at — and the only one it shows. */
  initialTab?: ConfigTab
}

/** HDMI video settings: the names the firmware's q2e_video.h accepts. */
const VIDEO_MODES: Array<{ value: string; label: string }> = [
  { value: 'off', label: 'Off: sharp colour, green text (default)' },
  { value: 'color_tv', label: 'Color TV' },
  { value: 'green', label: 'Green phosphor' },
  { value: 'amber', label: 'Amber phosphor' },
  { value: 'white', label: 'White phosphor' },
]

const SCANLINE_LEVELS = [0, 25, 50, 75]

/** CPU speed ladder: the numbers POST /api/config accepts for "speed". */
const CPU_SPEEDS: Array<{ value: number; label: string }> = [
  { value: 0, label: '1.023 MHz — stock Apple //e (default)' },
  { value: 1, label: '3.58 MHz — TransWarp' },
  { value: 2, label: '7.16 MHz — TransWarp II / Zip Chip ceiling' },
]

/** RamWorks III memory sizes: the strings POST /api/config accepts for "ramworks". */
const RAMWORKS_SIZES: Array<{ value: string; label: string }> = [
  { value: '64KB',  label: '64 KB — Stock Apple //e 80-Col Aux (1 bank)' },
  { value: '256KB', label: '256 KB — RamWorks (4 banks)' },
  { value: '512KB', label: '512 KB — RamWorks (8 banks)' },
  { value: '1MB',   label: '1 MB — Classic RamWorks III (16 banks)' },
  { value: '4MB',   label: '4 MB — RamWorks III (64 banks)' },
  { value: '8MB',   label: '8 MB — RamWorks III (128 banks)' },
  { value: '16MB',  label: '16 MB — Full DDR3 RamWorks (256 banks)' },
]

const CPU_SPEED_SHORT: Record<number, string> = {
  0: '1.023 MHz',
  1: '3.58 MHz',
  2: '7.16 MHz',
}

const cpuSpeedShort = (rate?: number) => CPU_SPEED_SHORT[rate ?? 0] ?? '1.023 MHz'

const VIDEO_MODE_SHORT: Record<string, string> = {
  off: 'Off',
  color_tv: 'Color TV',
  green: 'Green',
  amber: 'Amber',
  white: 'White',
}

const videoModeShort = (mode?: string) => VIDEO_MODE_SHORT[mode ?? 'off'] ?? mode ?? 'Off'

const scanlineLabel = (level?: number) =>
  level === 0 || level === undefined ? 'Off' : `Darken ${level}%`

const SLOT_NUMBERS = [1, 2, 3, 4, 5, 6, 7] as const

const CLOCK_LABELS: Record<string, string> = {
  prodos_clk_patch: 'ProDOS RTC Patch',
  nsc: 'No-Slot Clock (DS1216/DS1315)',
  thunderclock: 'ThunderClock Plus (Slot 2)',
  none: 'None',
}

const TIMEZONE_OPTIONS = [
  { tz: -12, label: 'UTC-12:00 (Baker Island, Howland Island)' },
  { tz: -11, label: 'UTC-11:00 (American Samoa, Niue)' },
  { tz: -10, label: 'UTC-10:00 (Hawaii, Tahiti, Honolulu)' },
  { tz: -9,  label: 'UTC-09:00 (Alaska, Anchorage)' },
  { tz: -8,  label: 'UTC-08:00 (Pacific Time: LA, SF, Seattle, Vancouver)' },
  { tz: -7,  label: 'UTC-07:00 (Mountain Time: Denver, Phoenix, Calgary)' },
  { tz: -6,  label: 'UTC-06:00 (Central Time: Chicago, Dallas, Mexico City)' },
  { tz: -5,  label: 'UTC-05:00 (Eastern Time: New York, Miami, Toronto)' },
  { tz: -4,  label: 'UTC-04:00 (Atlantic Time: Halifax, Santiago, Manaus)' },
  { tz: -3,  label: 'UTC-03:00 (Buenos Aires, São Paulo, Rio)' },
  { tz: -2,  label: 'UTC-02:00 (South Georgia, Mid-Atlantic)' },
  { tz: -1,  label: 'UTC-01:00 (Azores, Cape Verde)' },
  { tz: 0,   label: 'UTC+00:00 (UTC / GMT: London, Dublin, Lisbon, Accra)' },
  { tz: 1,   label: 'UTC+01:00 (Central Europe: Paris, Berlin, Rome, Madrid)' },
  { tz: 2,   label: 'UTC+02:00 (Eastern Europe: Athens, Cairo, Jerusalem, Kyiv)' },
  { tz: 3,   label: 'UTC+03:00 (Moscow, Riyadh, Nairobi, Istanbul, Doha)' },
  { tz: 4,   label: 'UTC+04:00 (Dubai, Baku, Tbilisi, Yerevan)' },
  { tz: 5,   label: 'UTC+05:00 (Karachi, Tashkent, Islamabad)' },
  { tz: 6,   label: 'UTC+06:00 (Dhaka, Almaty, Omsk)' },
  { tz: 7,   label: 'UTC+07:00 (Bangkok, Jakarta, Hanoi, Ho Chi Minh)' },
  { tz: 8,   label: 'UTC+08:00 (Singapore, Perth, Beijing, Taipei, Manila, HK)' },
  { tz: 9,   label: 'UTC+09:00 (Tokyo, Seoul, Osaka, Sapporo)' },
  { tz: 10,  label: 'UTC+10:00 (Sydney, Melbourne, Brisbane, Vladivostok)' },
  { tz: 11,  label: 'UTC+11:00 (Solomon Islands, New Caledonia)' },
  { tz: 12,  label: 'UTC+12:00 (Auckland, Fiji, Wellington)' },
  { tz: 13,  label: 'UTC+13:00 (Samoa, Tonga)' },
  { tz: 14,  label: 'UTC+14:00 (Line Islands, Kiritimati)' },
]

export function ConfigPane({
  onClose,
  onWarmReset,
  onColdBoot,
  onBootPreset,
  onSplashUpload,
  call,
  apiBase = '',
  connected,
  overWifi,
  serialConnected = false,
  onDisconnect,
  connState: _connState,
  gamepadName: propGamepadName = null,
  gamepadPdl0 = PADDLE_CENTER,
  gamepadPdl1 = PADDLE_CENTER,
  gamepadButtons = 0,
  gamepadEnabled = true,
  onGamepadEnabledChange,
  initialTab = 'wifi',
}: Props) {
  const [tabOverride, setTabOverride] = useState<ConfigTab | null>(null)
  const [builtBundleFile, setBuiltBundleFile] = useState<File | null>(null)
  useEffect(() => {
    setTabOverride(null)
  }, [initialTab])
  const activeTab = tabOverride ?? initialTab
  const currentSection = CONFIG_SECTIONS.find((s) => s.id === activeTab)
  const [updating, setUpdating] = useState(false)

  const modalRef = useRef<HTMLElement>(null)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  // Focus management: focus modal on open, trap Tab, and restore focus on close.
  useEffect(() => {
    const prevFocus = document.activeElement instanceof HTMLElement ? document.activeElement : null
    const modal = modalRef.current
    if (modal) {
      const firstFocusable = modal.querySelector<HTMLElement>(
        'button:not(:disabled), [href], input:not(:disabled), select:not(:disabled), textarea:not(:disabled), [tabindex]:not([tabindex="-1"])',
      )
      ;(firstFocusable ?? modal).focus()
    }
    return () => {
      prevFocus?.focus()
    }
  }, [])

  // Escape closes the popup; Tab stays inside the dialog.
  useEffect(() => {
    const h = (e: KeyboardEvent) => {
      if (e.key === 'Escape' && onClose && !updating) {
        onClose()
        return
      }
      if (e.key === 'Tab' && modalRef.current) {
        const focusables = Array.from(
          modalRef.current.querySelectorAll<HTMLElement>(
            'button:not(:disabled), [href], input:not(:disabled), select:not(:disabled), textarea:not(:disabled), [tabindex]:not([tabindex="-1"])',
          ),
        ).filter((el) => el.offsetParent !== null)
        if (focusables.length === 0) return
        const first = focusables[0]
        const last = focusables[focusables.length - 1]
        if (e.shiftKey && document.activeElement === first) {
          e.preventDefault()
          last.focus()
        } else if (!e.shiftKey && document.activeElement === last) {
          e.preventDefault()
          first.focus()
        }
      }
    }
    window.addEventListener('keydown', h)
    return () => window.removeEventListener('keydown', h)
  }, [onClose, updating])

  // Wi-Fi State
  const [wifi, setWifi] = useState<WifiStatus | null>(null)
  const [config, setConfig] = useState<BoardConfig | null>(null)
  const [loading, setLoading] = useState(false)
  const [scanning, setScanning] = useState(false)
  const [joining, setJoining] = useState(false)
  const [scanResults, setScanResults] = useState<WifiAp[]>([])
  const [inputSsid, setInputSsid] = useState('')
  const [inputPass, setInputPass] = useState('')
  const passRef = useRef<HTMLInputElement>(null)
  const [showPass, setShowPass] = useState(false)
  const [statusMsg, setStatusMsg] = useState<string | null>(null)
  const [splashEnabled, setSplashEnabled] = useState(true)

  // Web API token & auth requirement (board_cfg.c keeps it in NVS).
  const [tokenDraft, setTokenDraft] = useState(() => getToken())
  const [authRequired, setAuthRequired] = useState(false)
  const [authLoading, setAuthLoading] = useState(false)
  const [tokenMsg, setTokenMsg] = useState<string | null>(null)

  // Card Profile & Bundle state
  const [profileInfo, setProfileInfo] = useState<{
    profile: string
    description?: string
    base?: string
    custom?: boolean
    debugger?: boolean
    modified?: boolean
    just_flashed?: boolean
    card_mask?: number
    motherboard?: { ramworks?: string; clock?: string; rom_set?: string; rom_staged?: boolean }
    slots: Record<string, string>
    build?: { date?: string; time?: string }
  } | null>(null)
  const [profileLoading, setProfileLoading] = useState(false)

  const fetchProfile = async () => {
    if (!connected) return
    setProfileLoading(true)
    try {
      const res = await call('GET', '/api/profile')
      if (res.ok) {
        setProfileInfo(await res.json())
      }
    } catch (e: any) {
      console.warn('Profile fetch failed:', e)
    } finally {
      setProfileLoading(false)
    }
  }

  const fetchAuth = async () => {
    if (!connected) return
    setAuthLoading(true)
    try {
      const res = await call('GET', '/api/auth')
      if (res.ok) {
        const data = await res.json()
        setAuthRequired(Boolean(data.auth_required))
        if (data.token) {
          setTokenDraft(data.token)
          if (!getToken()) saveApiToken(data.token)
        }
      }
    } catch (e: any) {
      console.warn('Auth fetch failed:', e)
    } finally {
      setAuthLoading(false)
    }
  }

  // Fetching is scoped to the active section so opening one dialog does not
  // fire 5 unnecessary serial/HTTP requests for unrelated sections.

  /** The switch: applied on the board at once, and only the switch (no token needed). */
  const setAuthOnBoard = async (on: boolean) => {
    const was = authRequired
    setAuthRequired(on)
    setTokenMsg(on ? 'Turning the token requirement on…' : 'Turning the token requirement off…')
    try {
      const res = await call('POST', '/api/auth', { enabled: on })
      if (!res.ok) throw new Error(String(res.status))
      const data = await res.json()
      setAuthRequired(Boolean(data.auth_required))
      if (data.token) {
        setTokenDraft(data.token)
        saveApiToken(data.token)   // the browser keeps the code it will need when it is on
      }
      setTokenMsg(data.auth_required ? '✔ Token now required' : '✔ Token no longer required')
    } catch (e: any) {
      setAuthRequired(was)
      setTokenMsg(`✖ The board did not change it (${e?.message ?? e})`)
    }
  }

  /** Save button: the token text only; the switch is applied by setAuthOnBoard. */
  const saveAuthToBoard = async () => {
    const cleanTok = tokenDraft.trim().toUpperCase()
    if (!cleanTok) return rotateToken()   // empty field: the board makes one
    if (cleanTok.length !== 4) {
      setTokenMsg('✖ Token must be exactly 4 characters')
      return
    }
    setTokenMsg('Saving to board…')
    try {
      const res = await call('POST', '/api/auth', {
        token: cleanTok,
      })
      if (res.ok) {
        const data = await res.json()
        setAuthRequired(Boolean(data.auth_required))
        const tok = data.token || cleanTok
        setTokenDraft(tok)
        saveApiToken(tok)
        setTokenMsg('✔ Saved to board & browser')
      } else {
        const err = await res.json().catch(() => ({}))
        setTokenMsg(`✖ Error saving to board: ${err.error || res.status}`)
      }
    } catch {
      setTokenMsg('✖ No answer from the board')
    }
  }

  const rotateToken = async () => {
    setTokenMsg('Generating random token…')
    try {
      const res = await call('POST', '/api/auth', { rotate: true })
      if (res.ok) {
        const data = await res.json()
        setAuthRequired(Boolean(data.auth_required))
        setTokenDraft(data.token)
        saveApiToken(data.token)
        setTokenMsg(`✔ New token generated: ${data.token}`)
      } else {
        setTokenMsg(`✖ Error: ${res.status}`)
      }
    } catch {
      setTokenMsg('✖ No answer from the board')
    }
  }

  const forgetToken = () => {
    saveApiToken('')
    setTokenDraft('')
    setTokenMsg('Cleared from this browser.')
  }

  // Boot splash artwork (SPIFFS)
  const [splashInfo, setSplashInfo] = useState<SplashInfo | null>(null)
  const [splashBusy, setSplashBusy] = useState(false)
  const splashCanvasRef = useRef<HTMLCanvasElement>(null)
  const splashFileRef = useRef<HTMLInputElement>(null)

  // RTC & NTP State
  const [rtc, setRtc] = useState<RtcStatus | null>(null)
  const [ntp, setNtp] = useState<NtpStatus | null>(null)
  const [ntpServer, setNtpServer] = useState('pool.ntp.org')
  const browserTz = useMemo(() => Math.round(-new Date().getTimezoneOffset() / 60), [])
  const [selectedTz, setSelectedTz] = useState<number>(() => Math.round(-new Date().getTimezoneOffset() / 60))
  const [syncingRtc, setSyncingRtc] = useState(false)
  const [syncingNtp, setSyncingNtp] = useState(false)
  const [savingTz, setSavingTz] = useState(false)
  const [manualDateTime, setManualDateTime] = useState('')
  const [settingManualTime, setSettingManualTime] = useState(false)

  // USB Host State
  const [host, setHost] = useState<HostStatus | null>(null)
  const [togglingHost, setTogglingHost] = useState(false)

  // Gamepad & Bluetooth State (polled once in App.tsx)
  const gamepadConnected = Boolean(propGamepadName)
  const gamepadName = propGamepadName ?? ''
  const pdl0 = gamepadPdl0
  const pdl1 = gamepadPdl1
  const buttonsState = gamepadButtons
  const setGamepadEnabled = (v: boolean) => onGamepadEnabledChange?.(v)
  const [bleStatus, setBleStatus] = useState<string | null>(null)

  const fetchStatus = async (forceSplash = false) => {
    if (!connected) return
    try {
      setLoading(true)
      const needsWifi = activeTab === 'wifi' || activeTab === 'rtc'
      const needsConfig =
        activeTab === 'profile' ||
        activeTab === 'boot' ||
        activeTab === 'video' ||
        activeTab === 'speed' ||
        activeTab === 'update'
      const needsRtc = activeTab === 'rtc'
      const needsHost = activeTab === 'host'
      const needsProfile = activeTab === 'profile' || activeTab === 'boot' || activeTab === 'update'
      const needsAuth = activeTab === 'security'
      const needsSplash = activeTab === 'profile'

      const tasks: Promise<void>[] = []

      if (needsWifi) {
        tasks.push(
          call('GET', '/api/wifi').then(async (res) => {
            if (res.ok) setWifi(await res.json())
          }),
        )
      }
      if (needsConfig) {
        tasks.push(
          call('GET', '/api/config').then(async (res) => {
            if (!res.ok) return
            const c: BoardConfig = await res.json()
            setConfig(c)
            setSplashEnabled(Boolean(c.splash))
            if (typeof c.auth_required === 'boolean') setAuthRequired(c.auth_required)
            if (c.token) {
              setTokenDraft(c.token)
              if (!getToken()) saveApiToken(c.token)
            }
          }),
        )
      }
      if (needsRtc) {
        tasks.push(
          call('GET', '/api/rtc').then(async (res) => {
            if (!res.ok) return
            const r: RtcStatus = await res.json()
            setRtc(r)
            if (typeof r.tz === 'number') setSelectedTz(r.tz)
          }),
          call('GET', '/api/ntp').then(async (res) => {
            if (!res.ok) return
            const n: NtpStatus = await res.json()
            setNtp(n)
            if (n.server) setNtpServer(n.server)
          }),
        )
      }
      if (needsHost) {
        tasks.push(
          call('GET', '/api/host').then(async (res) => {
            if (res.ok) setHost(await res.json())
          }),
        )
      }
      if (needsProfile) tasks.push(fetchProfile())
      if (needsAuth) tasks.push(fetchAuth())
      if (needsSplash) tasks.push(refreshSplash(forceSplash))

      await Promise.allSettled(tasks)
    } catch (e: any) {
      console.warn('Config fetch error:', e)
    } finally {
      setLoading(false)
    }
  }

  useEffect(() => {
    // On opening, section switch, or connecting; ↻ refreshes. A timer would talk over a USB file transfer.
    void fetchStatus()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [activeTab, connected])

  // Wi-Fi actions
  const handleScan = async () => {
    setScanning(true)
    setStatusMsg('Scanning for 2.4 GHz Wi-Fi networks...')
    try {
      const res = await call('GET', '/api/wifi/scan')
      if (res.ok) {
        const list: WifiAp[] = await res.json()
        const unique = Array.from(new Map(list.map((item) => [item.ssid, item])).values())
        unique.sort((a, b) => b.rssi - a.rssi)
        setScanResults(unique)
        setStatusMsg(`Found ${unique.length} visible network(s).`)
      } else {
        setStatusMsg('Scan failed (HTTP ' + res.status + ')')
      }
    } catch (e: any) {
      setStatusMsg('Scan failed: ' + (e?.message || String(e)))
    } finally {
      setScanning(false)
    }
  }

  /** Follow a join until it settles.  The link can drop on the way, which isn't an answer. */
  const watchJoin = async (ssid: string) => {
    for (let i = 0; i < 25; i++) {
      await new Promise((resolve) => setTimeout(resolve, 2000))
      if (!mountedRef.current) return
      let w: WifiStatus
      try {
        const res = await call('GET', '/api/wifi')
        if (!mountedRef.current) return
        if (!res.ok) continue
        w = await res.json()
        if (!mountedRef.current) return
      } catch {
        if (!mountedRef.current) return
        if (overWifi) setStatusMsg(`The board left this network to try "${ssid}". This page comes back if that fails.`)
        continue
      }
      setWifi(w)
      if (w.error) return setStatusMsg(`${w.error}. Staying on "${w.saved}".`)
      if (w.state === 'connected' && w.ssid === ssid) {
        setInputPass('')
        return setStatusMsg(`Joined "${ssid}" at ${w.ip}. Saved for the next restart.`)
      }
    }
    if (!mountedRef.current) return
    setStatusMsg(`No answer yet from "${ssid}". Over USB, or on the board's network at 192.168.4.1, Config shows where it got to.`)
  }

  const handleConnect = async (e: React.FormEvent) => {
    e.preventDefault()
    const ssid = inputSsid.trim()
    if (!ssid) {
      setStatusMsg('Which network?')
      return
    }
    setStatusMsg(`Joining "${ssid}"...`)
    setJoining(true)
    try {
      const res = await call('POST', '/api/wifi', { ssid, password: inputPass })
      if (res.ok) await watchJoin(ssid)
      else setStatusMsg((await res.json()).message ?? `The board answered ${res.status}`)
    } catch (err: any) {
      setStatusMsg('Error: ' + (err?.message || String(err)))
    } finally {
      setJoining(false)
    }
  }

  const handleDisconnect = async () => {
    setStatusMsg('Leaving the network...')
    try {
      const res = await call('POST', '/api/wifi/disconnect')
      if (res.ok) {
        setStatusMsg('Off the network until Reconnect or a restart.')
        setTimeout(fetchStatus, 1000)
      }
    } catch (err: any) {
      setStatusMsg('Error: ' + (err?.message || String(err)))
    }
  }

  const handleReconnect = async () => {
    const ssid = wifi?.saved ?? ''
    setStatusMsg(`Joining "${ssid}"...`)
    setJoining(true)
    try {
      await call('POST', '/api/wifi/reconnect')
      await watchJoin(ssid)
    } catch (err: any) {
      setStatusMsg('Error: ' + (err?.message || String(err)))
    } finally {
      setJoining(false)
    }
  }

  // RTC actions
  const handleSyncRtcBrowser = async () => {
    setSyncingRtc(true)
    setStatusMsg('Syncing DS3231 RTC to browser system clock...')
    try {
      const now = Date.now()
      const tzOffset = selectedTz
      const res = await call('POST', '/api/rtc', { epoch: now, tz: tzOffset, action: 'set_time' })
      if (res.ok) {
        const r = await res.json()
        setRtc(r)
        setStatusMsg(`RTC synced to browser time: ${r.datetime} (UTC${tzOffset >= 0 ? '+' : ''}${tzOffset})`)
      } else {
        setStatusMsg('RTC sync failed: HTTP ' + res.status)
      }
    } catch (e: any) {
      setStatusMsg('RTC sync error: ' + (e?.message || String(e)))
    } finally {
      setSyncingRtc(false)
    }
  }

  const handleSyncNtp = async () => {
    setSyncingNtp(true)
    setStatusMsg(`Requesting NTP sync from "${ntpServer}"...`)
    try {
      const res = await call('POST', '/api/ntp', { server: ntpServer, tz: selectedTz })
      if (res.ok) {
        const data = await res.json()
        setNtp(data)
        setStatusMsg(data.synced ? `NTP synchronized successfully with ${data.server}!` : 'NTP sync timed out.')
        void fetchStatus()
      } else {
        setStatusMsg('NTP sync request failed: HTTP ' + res.status)
      }
    } catch (e: any) {
      setStatusMsg('NTP sync error: ' + (e?.message || String(e)))
    } finally {
      setSyncingNtp(false)
    }
  }

  const handleSaveTz = async () => {
    setSavingTz(true)
    setStatusMsg(`Saving timezone UTC${selectedTz >= 0 ? '+' : ''}${selectedTz}...`)
    try {
      const res = await call('POST', '/api/rtc', { tz: selectedTz })
      if (res.ok) {
        const r: RtcStatus = await res.json()
        setRtc(r)
        setStatusMsg(`Timezone saved: UTC${selectedTz >= 0 ? '+' : ''}${selectedTz}. RTC clock updated: ${r.datetime}`)
      } else {
        setStatusMsg('Failed to save timezone: HTTP ' + res.status)
      }
    } catch (e: any) {
      setStatusMsg('Error saving timezone: ' + (e?.message || String(e)))
    } finally {
      setSavingTz(false)
    }
  }

  const handleSetManualTime = async () => {
    if (!manualDateTime) {
      setStatusMsg('Please select or enter a date and time first.')
      return
    }
    setSettingManualTime(true)
    setStatusMsg(`Setting manual board clock to ${manualDateTime}...`)
    try {
      const epoch = new Date(manualDateTime).getTime()
      if (isNaN(epoch)) {
        setStatusMsg('Invalid date/time input.')
        return
      }
      const res = await call('POST', '/api/rtc', { epoch, tz: selectedTz, action: 'set_time' })
      if (res.ok) {
        const r: RtcStatus = await res.json()
        setRtc(r)
        setStatusMsg(`Board clock updated: ${r.datetime} (UTC${selectedTz >= 0 ? '+' : ''}${selectedTz})`)
      } else {
        setStatusMsg('Failed to set manual time: HTTP ' + res.status)
      }
    } catch (e: any) {
      setStatusMsg('Error setting time: ' + (e?.message || String(e)))
    } finally {
      setSettingManualTime(false)
    }
  }

  // USB Host power toggle
  const handleToggleHostPower = async () => {
    setTogglingHost(true)
    const targetState = !host?.power
    try {
      const res = await call('POST', '/api/host', { power: targetState })
      if (res.ok) {
        const data: HostStatus = await res.json()
        setHost(data)
        setStatusMsg(`USB Host Port 2 (J11) 5V Power: ${data.power ? 'ON' : 'OFF'}`)
      }
    } catch (e: any) {
      setStatusMsg('Host power toggle error: ' + (e?.message || String(e)))
    } finally {
      setTogglingHost(false)
    }
  }

  // Web Bluetooth pairing
  const handlePairBle = async () => {
    if (typeof navigator === 'undefined' || !(navigator as any).bluetooth) {
      setBleStatus('Web Bluetooth is not supported on this browser (use Chrome or Edge).')
      return
    }
    try {
      setBleStatus('Scanning for Bluetooth LE devices...')
      const device = await (navigator as any).bluetooth.requestDevice({
        acceptAllDevices: true,
        optionalServices: ['battery_service', 'human_interface_device', 0x1812],
      })
      setBleStatus(`Paired Bluetooth Device: ${device.name || 'Unnamed'} (ID: ${device.id.slice(0, 8)}...)`)
    } catch (e: any) {
      if (e.name === 'NotFoundError') {
        setBleStatus('Bluetooth scan cancelled.')
      } else {
        setBleStatus('Bluetooth error: ' + (e?.message || String(e)))
      }
    }
  }

  const toggleSplash = async (enabled: boolean) => {
    setSplashEnabled(enabled)
    try {
      await call('POST', '/api/config', { splash: enabled })
    } catch (e) {
      console.warn('Splash toggle error:', e)
    }
  }

  const splashOverlay = useMemo<SplashOverlayInfo>(
    () => ({
      profile: profileInfo?.profile,
      slots: profileInfo?.slots,
      clock: profileInfo?.motherboard?.clock,
      clockLabel:
        CLOCK_LABELS[profileInfo?.motherboard?.clock ?? ''] ??
        profileInfo?.motherboard?.clock,
      ip: config?.ip || wifi?.ip,
      wifiConnected: wifi?.connected ?? Boolean(config?.ip && config.ip !== '0.0.0.0'),
      ntpSynced: ntp?.synced,
      diskReady: true,
      version: config?.version,
    }),
    [profileInfo, config, wifi, ntp],
  )

  useEffect(() => {
    if (activeTab !== 'profile' || !splashCanvasRef.current) return
    const cached = getCachedSplashBytes()
    if (cached) drawSplash(splashCanvasRef.current, cached, splashOverlay)
  }, [activeTab, splashOverlay, splashInfo])

  /** Re-read the splash artwork (using cached bytes unless forced) and repaint the preview. */
  const refreshSplash = async (force = false) => {
    if (!connected) return
    try {
      const cached = force ? null : getCachedSplashBytes()
      if (cached && splashCanvasRef.current) {
        drawSplash(splashCanvasRef.current, cached, splashOverlay)
      }
      const infoPromise = call('GET', '/api/splash')
      const dataPromise = cached ? Promise.resolve(null) : call('GET', '/api/splash/data')
      const [infoRes, dataRes] = await Promise.all([infoPromise, dataPromise])
      if (infoRes.ok) setSplashInfo(await infoRes.json())
      if (dataRes?.ok) {
        setCachedSplashBytes(dataRes.data)
        if (splashCanvasRef.current) drawSplash(splashCanvasRef.current, dataRes.data, splashOverlay)
      }
    } catch (e) {
      console.warn('Splash status error:', e)
    }
  }

  const uploadSplash = async (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0]
    e.target.value = ''
    if (!file) return
    setSplashBusy(true)
    setStatusMsg(null)
    try {
      const raw = new Uint8Array(await file.arrayBuffer())
      // A .hgr dump is already pixels; anything else is converted here.
      const art = file.name.toLowerCase().endsWith('.hgr') ? normaliseSplash(raw) : await imageToSplash(file)
      await onSplashUpload(art)
      clearCachedSplashBytes()
      await refreshSplash(true)
    } catch (err: any) {
      setStatusMsg('Splash: ' + (err?.message || String(err)))
    } finally {
      setSplashBusy(false)
    }
  }

  const resetSplash = async () => {
    setSplashBusy(true)
    setStatusMsg(null)
    try {
      const res = await call('DELETE', '/api/splash')
      if (!res.ok) setStatusMsg((await res.json()).message ?? `The board answered ${res.status}`)
      clearCachedSplashBytes()
      await refreshSplash(true)
    } catch (err: any) {
      setStatusMsg('Splash: ' + (err?.message || String(err)))
    } finally {
      setSplashBusy(false)
    }
  }

  /** Re-read just /api/config: the HDMI tab polls this so the FPGA echo catches up. */
  const pollConfig = async () => {
    if (!connected) return
    try {
      const res = await call('GET', '/api/config')
      if (res.ok) setConfig(await res.json())
    } catch {
      /* the next tick tries again */
    }
  }

  const setVideoSetting = async (patch: {
    video?: string
    scanlines?: number
    drive_sound?: boolean
    analog_audio?: boolean
    hdmi_audio?: boolean
    speed?: number
    slow_disk?: boolean
    ramworks?: string
  }) => {
    try {
      const res = await call('POST', '/api/config', patch)
      if (!res.ok) {
        setStatusMsg((await res.json()).message ?? `The board answered ${res.status}`)
      } else {
        setStatusMsg(null)
      }
    } catch (e: any) {
      setStatusMsg('Error: ' + (e?.message || String(e)))
    }
    await pollConfig()
  }

  // The HDMI and CPU tabs poll once a second so the "FPGA reports" lines follow
  // the FPGA's echo; the other tabs refresh only on open and on ↻.
  useEffect(() => {
    if ((activeTab !== 'video' && activeTab !== 'speed') || !connected) return
    const id = setInterval(() => { void pollConfig() }, 1000)
    return () => clearInterval(id)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [activeTab, connected])

  const rssiPercent = (rssi: number) => Math.max(0, Math.min(100, Math.round(2 * (rssi + 100))))

  /** The FPGA answered and says it has no 0x49 register (an older bitstream). */
  const speedAbsent = config?.speed_known === true && config?.speed_present === false

  return (
    <div
      className="config-overlay"
      onMouseDown={(e) => {
        // backdrop click closes; clicks inside the dialog do not
        if (e.target === e.currentTarget && !updating) onClose?.()
      }}
    >
      <section
        ref={modalRef}
        className="pane config-pane config-modal"
        role="dialog"
        aria-modal="true"
        aria-labelledby="config-dialog-title"
        tabIndex={-1}
      >
        <header>
          <div className="pane-title-group">
            <h2 id="config-dialog-title" style={{ display: 'inline-flex', alignItems: 'center', gap: '7px' }}>
              <ConfigSectionIcon id={activeTab} size={15} />
              <span>{currentSection?.label ?? 'System & Device Control'}</span>
            </h2>
            <span className="hint">System &amp; Device Control</span>
          </div>
          <div className="pane-header-actions">
            <button
              type="button"
              onClick={() => void fetchStatus(true)}
              disabled={loading || profileLoading || updating}
              title="Refresh settings"
              aria-label="Refresh settings"
              style={{ display: 'inline-flex', alignItems: 'center', justifyContent: 'center' }}
            >
              <IconRefresh size={13} />
            </button>
            {onClose && (
              <button
                type="button"
                className="pane-close-btn"
                onClick={onClose}
                disabled={updating}
                aria-label="Close"
                title={updating ? 'Update in progress…' : 'Close'}
              >
                &times;
              </button>
            )}
          </div>
        </header>

      {statusMsg && (
        <div className="config-status-banner" role="status">
          {statusMsg}
        </div>
      )}

      {/* TAB 0: MODULAR SLOT PROFILES & BUNDLES */}
      {activeTab === 'profile' && (
        <div className="config-stack">
          {/* Active profile summary */}
          <div className="config-card profile-banner">
            <div style={{ display: 'flex', alignItems: 'center', gap: '8px', flexWrap: 'wrap' }}>
              <span style={{ fontSize: '12px', fontWeight: 600, color: 'var(--ink)' }}>Active Profile:</span>
              <span style={{ background: '#2ea043', color: '#fff', padding: '1px 8px', borderRadius: '10px', fontWeight: 'bold', fontSize: '11px' }}>
                {profileInfo?.profile ?? (connected ? 'Loading…' : 'Not connected')}
              </span>
              {profileInfo && (
                <span style={{ background: profileInfo.custom ? '#3b4252' : '#2a2620', color: profileInfo.custom ? '#88c0d0' : '#a8a29a', padding: '1px 6px', borderRadius: '10px', fontSize: '10px' }}>
                  {profileInfo.custom ? (profileInfo.base ? `Custom · ${profileInfo.base}` : 'Custom') : 'Factory (Read-Only)'}
                </span>
              )}
              {profileInfo?.debugger && (
                <span style={{ background: '#5b1e63', color: '#ff90fe', padding: '1px 6px', borderRadius: '10px', fontWeight: 600, fontSize: '10px' }}>
                  DBG
                </span>
              )}
              {profileInfo?.modified && (
                <span style={{ background: '#4a3b14', color: '#ebcb8b', padding: '1px 6px', borderRadius: '10px', fontWeight: 600, fontSize: '10px' }}>
                  MOD
                </span>
              )}
              {profileLoading && (
                <span style={{ color: '#a8a29a', fontSize: '10px' }}>Refreshing…</span>
              )}
              {profileInfo?.build?.date && (
                <span style={{ color: '#888', marginLeft: 'auto', fontSize: '10px' }}>
                  Built {profileInfo.build.date} {profileInfo.build.time}
                </span>
              )}
            </div>
            {profileInfo?.description && (
              <div style={{ color: '#a3be8c', marginTop: '6px', lineHeight: '1.4' }}>
                {profileInfo.description}
              </div>
            )}
          </div>

          {/* Motherboard & system configuration */}
          <div className="config-card">
            <div className="config-card-title" style={{ color: '#e08a4b' }}>
              Motherboard &amp; System
            </div>
            <div className="config-invariants">
              <div className="config-invariant-item">
                <span style={{ color: '#a3be8c', fontWeight: 'bold' }}>●</span>
                <span><strong>RamWorks III:</strong> {profileInfo?.motherboard?.ramworks ?? '—'} ($C073)</span>
              </div>
              <div className="config-invariant-item">
                <span style={{ color: profileInfo?.motherboard?.clock === 'none' ? '#888' : '#a3be8c', fontWeight: 'bold' }}>●</span>
                <span>
                  <strong>Clock:</strong>{' '}
                  {CLOCK_LABELS[profileInfo?.motherboard?.clock ?? ''] ??
                    profileInfo?.motherboard?.clock ??
                    '—'}
                </span>
              </div>
              <div className="config-invariant-item">
                <span style={{ color: profileInfo?.motherboard?.rom_staged ? '#a3be8c' : '#ebcb8b', fontWeight: 'bold' }}>●</span>
                <span><strong>ROM:</strong> {profileInfo?.motherboard?.rom_set ?? '—'}</span>
              </div>
            </div>
          </div>

          {/* Expansion slots 1–7 (only needed when using a legacy non-framebuffer splash) */}
          {splashInfo && splashInfo.source !== 'fb' && (
          <div className="config-card">
            <div className="config-card-title" style={{ color: '#88c0d0' }}>
              Expansion Slots (1–7)
            </div>
            <div className="config-slot-grid">
              {SLOT_NUMBERS.map((slotNum) => {
                const cardName = profileInfo?.slots?.[String(slotNum)] ?? (profileLoading ? 'Loading…' : '—')
                const isAux = slotNum === 3
                const lower = cardName.toLowerCase()
                const isEmpty = lower === '—' || lower.includes('empty') || lower.includes('none')
                return (
                  <div
                    key={slotNum}
                    className={`config-slot-item${isAux ? ' aux' : ''}${isEmpty ? ' empty' : ''}`}
                  >
                    <span style={{ fontWeight: 'bold', color: isAux ? '#e08a4b' : '#d08c2a', flexShrink: 0 }}>
                      S{slotNum}
                    </span>
                    <span style={{ color: isEmpty ? '#666' : '#eceff4', fontWeight: isEmpty ? 'normal' : 500, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                      {cardName}
                    </span>
                    {isAux && (
                      <span style={{ marginLeft: 'auto', fontSize: '10px', color: '#e08a4b', background: '#2c2219', padding: '1px 5px', borderRadius: '3px', flexShrink: 0 }}>
                        Aux 1 MB
                      </span>
                    )}
                  </div>
                )
              })}
            </div>
          </div>
          )}

          {/* Boot Splash Preview */}
          <div className="config-card">
            <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', marginBottom: '8px' }}>
              <div className="config-card-title" style={{ margin: 0, color: 'var(--ink)' }}>
                Boot Splash
              </div>
              <label style={{ display: 'inline-flex', alignItems: 'center', cursor: 'pointer', gap: '6px' }}>
                <input
                  type="checkbox"
                  checked={splashEnabled}
                  onChange={(e) => toggleSplash(e.target.checked)}
                />
                <span style={{ fontSize: '11px', color: splashEnabled ? '#2ea043' : '#888' }}>
                  {splashEnabled ? 'Enabled' : 'Disabled'}
                </span>
              </label>
            </div>

            <canvas
              ref={splashCanvasRef}
              style={{
                width: '100%',
                imageRendering: 'pixelated',
                border: '1px solid #38342c',
                borderRadius: '4px',
                background: '#000',
              }}
            />

            <div style={{ fontSize: '11px', color: '#888', margin: '8px 0 0' }}>
              Artwork:{' '}
              <strong style={{ color: 'var(--ink)' }}>
                {splashInfo?.source === 'fb'
                  ? 'built-in (720×480 framebuffer, cached)'
                  : splashInfo?.source === 'custom'
                    ? 'custom (SPIFFS)'
                    : 'built-in (280×160 hi-res)'}
              </strong>
              {splashInfo?.source !== 'fb' && splashInfo?.stored ? ` · ${splashInfo.stored} bytes` : ''}
            </div>

            {splashInfo?.source !== 'fb' && (
              <div style={{ display: 'flex', gap: '6px', marginTop: '10px' }}>
                <button
                  type="button"
                  className="btn-disk-action secondary"
                  style={{ flex: 1, padding: '5px' }}
                  disabled={!splashInfo?.stored || splashBusy}
                  onClick={resetSplash}
                  title="Delete the custom artwork; the built-in splash is used again"
                >
                  Reset to built-in
                </button>
              </div>
            )}
            <input
              ref={splashFileRef}
              type="file"
              accept="image/*,.hgr"
              style={{ display: 'none' }}
              onChange={uploadSplash}
            />
          </div>

          {/* Custom Profiles, Toolchain Check & Build Progress Modal */}
          <ProfileManager
            connected={connected}
            call={call}
            activeProfile={profileInfo}
            liveConfig={
              config
                ? {
                    video: config.video,
                    scanlines: config.scanlines,
                    speed: config.speed ?? 0,
                    ramworks: config.ramworks,
                  }
                : null
            }
            onChanged={() => void fetchStatus()}
            onFlashBuiltBundle={(file) => {
              setBuiltBundleFile(file)
              setTabOverride('update')
            }}
          />

          {/* Unified build & flash CLI reference */}
          <div className="config-card">
            <div className="config-card-title" style={{ color: 'var(--ink)' }}>
              CLI Build &amp; Flash (Same Bundle Contract)
            </div>
            <div style={{ display: 'flex', flexDirection: 'column', gap: '8px', color: '#ccc' }}>
              <div>
                <div style={{ marginBottom: '3px' }}>
                  <strong>1. Build &amp; Flash</strong> any factory or custom profile:
                </div>
                <pre className="config-cmd">python Tools/slot_profile.py flash gaming --build</pre>
              </div>
              <div>
                <div style={{ marginBottom: '3px' }}>
                  <strong>2. Start Local Build Server</strong> (unlocks slots &amp; Build button above):
                </div>
                <pre className="config-cmd">python Tools/profile_builder_server.py</pre>
              </div>
            </div>
          </div>
        </div>
      )}

      {/* TAB 1: WI-FI SETUP */}
      {activeTab === 'wifi' && (
        <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px', margin: '4px 0' }}>
          <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)', display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
            <span>📶 Wi-Fi Station & Access Point</span>
            <span style={{ fontSize: '11px', fontWeight: 'normal', color: wifi?.connected ? '#2ea043' : '#e06c75' }}>
              {wifi?.state === 'connecting' ? '◌ Joining...' : wifi?.connected ? `● Connected (${wifi.ip})` : '○ Not on a network'}
            </span>
          </h3>

          {wifi?.connected && (
            <div style={{ background: '#141c16', border: '1px solid #1d4027', borderRadius: '4px', padding: '8px', fontSize: '11px', marginBottom: '10px' }}>
              <div><strong>Active SSID:</strong> {wifi.ssid}</div>
              <div><strong>Station IP:</strong> <a href={`http://${wifi.ip}/`} target="_blank" rel="noreferrer" style={{ color: '#e08a4b' }}>{wifi.ip}</a></div>
              <div><strong>Signal Strength:</strong> {wifi.rssi} dBm ({rssiPercent(wifi.rssi)}%)</div>
              <div style={{ marginTop: '6px' }}>
                <button type="button" className="btn-disk-action secondary" style={{ padding: '3px 8px', fontSize: '11px' }} onClick={handleDisconnect} disabled={joining}>
                  Disconnect
                </button>
                {overWifi && <span style={{ fontSize: '10px', color: '#a0988c', marginLeft: '8px' }}>This page may be on this network, and would go with it. USB or a restart brings it back.</span>}
              </div>
            </div>
          )}

          {!wifi?.connected && wifi?.saved && (
            <div style={{ fontSize: '11px', color: '#c9c3b6', marginBottom: '8px', display: 'flex', alignItems: 'center', gap: '8px' }}>
              <span>Saved network: <strong>{wifi.saved}</strong></span>
              <button type="button" className="btn-disk-action secondary" style={{ padding: '3px 8px', fontSize: '11px' }} onClick={handleReconnect} disabled={joining}>
                Reconnect
              </button>
            </div>
          )}

          <div style={{ background: '#1a1917', border: '1px solid #2f2c25', borderRadius: '4px', padding: '8px', fontSize: '11px', marginBottom: '10px', color: '#a0988c' }}>
            <div><strong>SoftAP Hotspot:</strong> {wifi?.ap_ssid || 'Apple2e-Q20K'} (Open)</div>
            <div><strong>Direct AP IP:</strong> <a href="http://192.168.4.1/" target="_blank" rel="noreferrer" style={{ color: '#e08a4b' }}>192.168.4.1</a></div>
          </div>

          <form onSubmit={handleConnect} style={{ display: 'flex', flexDirection: 'column', gap: '8px' }}>
            <div style={{ display: 'flex', gap: '6px', alignItems: 'center' }}>
              <div style={{ flex: 1 }}>
                <input
                  type="text"
                  aria-label="Wi-Fi network name"
                  placeholder="Wi-Fi SSID / Network Name"
                  value={inputSsid}
                  onChange={(e) => setInputSsid(e.target.value)}
                  style={{ width: '100%', background: '#141311', border: '1px solid #454035', color: '#fff', padding: '6px 8px', borderRadius: '4px', fontSize: '12px' }}
                />
              </div>
              <button
                type="button"
                className="btn-disk-action secondary"
                onClick={handleScan}
                disabled={scanning}
                style={{ whiteSpace: 'nowrap', padding: '6px 10px', fontSize: '11px' }}
                title="Scan nearby 2.4 GHz Wi-Fi networks"
              >
                {scanning ? 'Scanning…' : '🔍 Scan APs'}
              </button>
            </div>

            {scanResults.length > 0 && (
              <div style={{ background: '#141311', border: '1px solid #332f27', borderRadius: '4px', maxHeight: '120px', overflowY: 'auto', padding: '4px' }}>
                <div style={{ fontSize: '10px', color: '#888', padding: '2px 4px' }}>Detected Wi-Fi Networks (click to select):</div>
                {scanResults.map((ap) => (
                  <button
                    type="button"
                    key={ap.ssid}
                    className={'wifi-ap' + (inputSsid === ap.ssid ? ' selected' : '')}
                    onClick={() => {
                      setInputSsid(ap.ssid)
                      setInputPass('')
                      if (ap.auth) passRef.current?.focus()
                    }}
                  >
                    <span>{ap.auth ? '🔒 ' : ''}{ap.ssid}</span>
                    <span className="wifi-ap-signal">{ap.rssi} dBm ({rssiPercent(ap.rssi)}%)</span>
                  </button>
                ))}
              </div>
            )}

            <div style={{ display: 'flex', gap: '6px', alignItems: 'center' }}>
              <input
                ref={passRef}
                type={showPass ? 'text' : 'password'}
                autoComplete="off"
                aria-label="Wi-Fi password"
                placeholder="Password (leave blank if open)"
                value={inputPass}
                onChange={(e) => setInputPass(e.target.value)}
                style={{ flex: 1, background: '#141311', border: '1px solid #454035', color: '#fff', padding: '6px 8px', borderRadius: '4px', fontSize: '12px' }}
              />
              <button
                type="button"
                className="btn-disk-action secondary"
                onClick={() => setShowPass((s) => !s)}
                style={{ padding: '6px 8px', fontSize: '11px' }}
                title={showPass ? 'Hide password' : 'Show password'}
                aria-label={showPass ? 'Hide password' : 'Show password'}
              >
                {showPass ? '🙈' : '👁️'}
              </button>
            </div>

            <div>
              <button type="submit" className="btn-disk-action" style={{ width: '100%', padding: '6px' }} disabled={joining}>
                {joining ? 'Joining...' : 'Join'}
              </button>
              <div style={{ fontSize: '10px', color: '#a0988c', marginTop: '6px' }}>
                2.4 GHz only. A network is saved once it works; if it doesn't, the board goes back to the one it had.
              </div>
            </div>
          </form>
        </div>
      )}

      {/* TAB 2: TIME & RTC SETTINGS */}
      {activeTab === 'rtc' && (
        <div style={{ display: 'flex', flexDirection: 'column', gap: '8px' }}>
          {/* Real-Time Clock & Current Board Time */}
          <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px' }}>
            <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)', display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
              <span>⏰ Real-Time Clock & System Time</span>
              <span style={{ fontSize: '11px', color: rtc?.osf ? '#e06c75' : '#2ea043' }}>
                {rtc?.osf ? '⚠ Power Lost (OSF Set)' : '✔ Oscillator Running'}
              </span>
            </h3>

            <div style={{ background: '#111311', border: '1px solid #233023', borderRadius: '4px', padding: '10px', textAlign: 'center', marginBottom: '8px' }}>
              <div style={{ fontSize: '20px', fontFamily: 'monospace', fontWeight: 'bold', color: '#7ee787', letterSpacing: '1px' }}>
                {rtc?.datetime || '----/--/-- --:--:--'}
              </div>
              <div style={{ fontSize: '11px', color: '#8b949e', marginTop: '4px' }}>
                Timezone: <strong style={{ color: '#79c0ff' }}>UTC{selectedTz >= 0 ? `+${selectedTz}` : selectedTz}:00</strong>
                {' · '}Source: <strong style={{ color: rtc?.ntp_synced ? '#7ee787' : '#d2a8ff' }}>{rtc?.ntp_synced ? 'NTP Network' : 'RTC Battery Hardware'}</strong>
                {' · '}Temp: <strong style={{ color: '#d2a8ff' }}>{rtc?.temp_c != null ? `${rtc.temp_c.toFixed(1)} °C` : '--'}</strong>
              </div>
            </div>

            <div style={{ display: 'flex', gap: '8px' }}>
              <button
                type="button"
                className="btn-disk-action"
                style={{ flex: 1, padding: '7px' }}
                onClick={handleSyncRtcBrowser}
                disabled={syncingRtc}
                title="Synchronize the hardware RTC to your computer/phone's exact browser time"
              >
                {syncingRtc ? 'Syncing...' : '⚡ Sync to Browser Time'}
              </button>
            </div>
            <div style={{ fontSize: '10px', color: '#7d776c', marginTop: '4px' }}>
              One-click sync: Programs the DS3231MZ registers and Apple //e No-Slot Clock directly from your browser's clock.
            </div>
          </div>

          {/* Timezone Configuration */}
          <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px' }}>
            <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)', display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
              <span>🌐 Timezone Settings</span>
              <span style={{ fontSize: '11px', color: '#8b949e' }}>
                Active: UTC{selectedTz >= 0 ? `+${selectedTz}` : selectedTz}:00
              </span>
            </h3>

            <div style={{ display: 'flex', flexDirection: 'column', gap: '8px' }}>
              <div>
                <label style={{ fontSize: '11px', color: '#a0988c', display: 'block', marginBottom: '3px' }}>
                  Select Timezone:
                </label>
                <select
                  value={selectedTz}
                  onChange={(e) => setSelectedTz(Number(e.target.value))}
                  style={{ width: '100%', background: '#141311', border: '1px solid #454035', color: '#fff', padding: '6px 8px', borderRadius: '4px', fontSize: '12px' }}
                >
                  {TIMEZONE_OPTIONS.map((opt) => (
                    <option key={opt.tz} value={opt.tz}>
                      {opt.label} {opt.tz === browserTz ? '★ Browser' : ''}
                    </option>
                  ))}
                </select>
              </div>

              <div style={{ display: 'flex', gap: '8px' }}>
                <button
                  type="button"
                  className="btn-disk-action"
                  style={{ flex: 1, padding: '6px' }}
                  onClick={handleSaveTz}
                  disabled={savingTz}
                  title="Save timezone to NVS and update RTC local clock"
                >
                  {savingTz ? 'Saving...' : '💾 Save Timezone'}
                </button>
                <button
                  type="button"
                  className="btn-disk-action secondary"
                  style={{ padding: '6px 12px' }}
                  onClick={() => setSelectedTz(browserTz)}
                  title={`Set dropdown to browser timezone (UTC${browserTz >= 0 ? '+' : ''}${browserTz})`}
                >
                  Match Browser (UTC{browserTz >= 0 ? `+${browserTz}` : browserTz})
                </button>
              </div>
              <div style={{ fontSize: '10px', color: '#7d776c' }}>
                The timezone offset is stored in NVS and applied whenever NTP synchronizes or ProDOS reads the clock.
              </div>
            </div>
          </div>

          {/* Manual Time & Date Setting */}
          <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px' }}>
            <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)' }}>
              📅 Set Date & Time Manually
            </h3>
            <div style={{ display: 'flex', gap: '8px', alignItems: 'center' }}>
              <input
                type="datetime-local"
                value={manualDateTime}
                onChange={(e) => setManualDateTime(e.target.value)}
                style={{ flex: 1, background: '#141311', border: '1px solid #454035', color: '#fff', padding: '5px 8px', borderRadius: '4px', fontSize: '12px' }}
              />
              <button
                type="button"
                className="btn-disk-action secondary"
                style={{ padding: '6px 12px' }}
                onClick={handleSetManualTime}
                disabled={settingManualTime || !manualDateTime}
                title="Program the DS3231MZ RTC to this specific date and time"
              >
                {settingManualTime ? 'Setting...' : 'Set Time'}
              </button>
            </div>
            <div style={{ fontSize: '10px', color: '#7d776c', marginTop: '4px' }}>
              Ideal for offline testing, retro dating (e.g. 1983-1988), or adjusting without internet access.
            </div>
          </div>

          {/* NTP Network Time Protocol */}
          <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px' }}>
            <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)', display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
              <span>🌐 NTP Network Time Protocol</span>
              <span style={{ fontSize: '11px', color: ntp?.synced ? '#2ea043' : '#d19a66' }}>
                {ntp?.synced ? '✔ Synced' : '○ Not Synced'}
              </span>
            </h3>

            <div style={{ display: 'flex', flexDirection: 'column', gap: '8px' }}>
              <div>
                <label style={{ fontSize: '11px', color: '#a0988c', display: 'block', marginBottom: '3px' }}>
                  NTP Time Server Host:
                </label>
                <input
                  type="text"
                  value={ntpServer}
                  onChange={(e) => setNtpServer(e.target.value)}
                  placeholder="pool.ntp.org"
                  style={{ width: '100%', background: '#141311', border: '1px solid #454035', color: '#fff', padding: '5px 8px', borderRadius: '4px', fontSize: '12px' }}
                />
              </div>

              <button
                type="button"
                className="btn-disk-action secondary"
                style={{ padding: '6px' }}
                onClick={handleSyncNtp}
                disabled={syncingNtp || !wifi?.connected}
                title={wifi?.connected ? 'Query NTP server and calibrate RTC' : 'Connect to Wi-Fi first to query NTP'}
              >
                {syncingNtp ? 'Querying NTP Server…' : '🌐 Sync NTP Now'}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* TAB 3: BLUETOOTH & WIRELESS GAMEPAD */}
      {activeTab === 'gamepad' && (
        <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px', margin: '4px 0' }}>
          <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)', display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
            <span>🎮 Bluetooth & USB Controller</span>
            <span style={{ fontSize: '11px', color: gamepadConnected ? '#2ea043' : '#888' }}>
              {gamepadConnected ? '✔ Controller Connected' : '○ No Controller Detected'}
            </span>
          </h3>

          <div style={{ background: '#141311', border: '1px solid #2f2c25', borderRadius: '4px', padding: '8px', fontSize: '11px', marginBottom: '10px' }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', marginBottom: '6px' }}>
              <strong>Device Status:</strong>
              <button
                type="button"
                className="btn-disk-action secondary"
                style={{ padding: '3px 8px', fontSize: '10px' }}
                onClick={handlePairBle}
                title="Pair a Bluetooth LE controller directly using Web Bluetooth"
              >
                📶 Pair BLE Device
              </button>
            </div>
            {bleStatus && <div style={{ color: '#d08c2a', marginBottom: '4px' }}>{bleStatus}</div>}
            <div><strong>Active Controller:</strong> {gamepadConnected ? gamepadName : 'None (plug in or pair Bluetooth controller)'}</div>
          </div>

          {/* Controller Visualizer & Paddle Meter */}
          <div style={{ background: '#121210', border: '1px solid #23221e', borderRadius: '4px', padding: '10px', marginBottom: '10px' }}>
            <div style={{ fontSize: '11px', fontWeight: 'bold', color: 'var(--ink)', marginBottom: '8px' }}>
              Apple //e Analog Paddles & Pushbuttons
            </div>

            <div style={{ display: 'flex', gap: '12px', alignItems: 'center', justifyContent: 'space-around' }}>
              {/* Left Stick Crosshair */}
              <div style={{ width: '80px', height: '80px', border: '1px solid #444', borderRadius: '50%', position: 'relative', background: '#181816' }}>
                <div style={{ position: 'absolute', left: '39px', top: '0', bottom: '0', width: '1px', background: '#333' }} />
                <div style={{ position: 'absolute', top: '39px', left: '0', right: '0', height: '1px', background: '#333' }} />
                <div
                  style={{
                    position: 'absolute',
                    width: '12px',
                    height: '12px',
                    borderRadius: '50%',
                    background: gamepadConnected ? '#e08a4b' : '#555',
                    left: `${(pdl0 / 255) * 68 + 6}px`,
                    top: `${(pdl1 / 255) * 68 + 6}px`,
                    transform: 'translate(-50%, -50%)',
                    boxShadow: gamepadConnected ? '0 0 6px #e08a4b' : 'none',
                  }}
                />
              </div>

              {/* Numerical Readings */}
              <div style={{ fontSize: '11px', display: 'flex', flexDirection: 'column', gap: '4px' }}>
                <div>Paddle 0 (X): <strong style={{ color: '#7ee787' }}>{pdl0}</strong> / 255</div>
                <div>Paddle 1 (Y): <strong style={{ color: '#7ee787' }}>{pdl1}</strong> / 255</div>
                <div style={{ display: 'flex', gap: '4px', marginTop: '4px' }}>
                  <span style={{ padding: '2px 6px', borderRadius: '3px', background: (buttonsState & PKT_BTN_PB0) ? '#2ea043' : '#222', color: (buttonsState & PKT_BTN_PB0) ? '#fff' : '#666' }}>
                    PB0 (OA)
                  </span>
                  <span style={{ padding: '2px 6px', borderRadius: '3px', background: (buttonsState & PKT_BTN_PB1) ? '#2ea043' : '#222', color: (buttonsState & PKT_BTN_PB1) ? '#fff' : '#666' }}>
                    PB1 (SA)
                  </span>
                  <span style={{ padding: '2px 6px', borderRadius: '3px', background: (buttonsState & PKT_BTN_PB2) ? '#2ea043' : '#222', color: (buttonsState & PKT_BTN_PB2) ? '#fff' : '#666' }}>
                    PB2
                  </span>
                </div>
              </div>
            </div>
          </div>

          <div style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', fontSize: '11px' }}>
            <span>Forward Controller to Apple //e:</span>
            <label style={{ display: 'inline-flex', alignItems: 'center', cursor: 'pointer', gap: '6px' }}>
              <input
                type="checkbox"
                checked={gamepadEnabled}
                onChange={(e) => setGamepadEnabled(e.target.checked)}
              />
              <span style={{ color: gamepadEnabled ? '#2ea043' : '#888' }}>
                {gamepadEnabled ? 'Active (Live)' : 'Muted'}
              </span>
            </label>
          </div>
          <div style={{ fontSize: '10px', color: '#7d776c', marginTop: '6px' }}>
            Standard mapping: Left Stick / D-Pad maps to PDL0/PDL1 analog paddles; Button A maps to Open-Apple (PB0); Button B maps to Solid-Apple (PB1). Compatible with all Apple II joystick games!
          </div>
        </div>
      )}

      {/* TAB 4: USB HOST PORT 2 (J11) */}
      {activeTab === 'host' && (
        <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px', margin: '4px 0' }}>
          <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)', display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
            <span>🔌 USB Host Port 2 (J11)</span>
            <span style={{ fontSize: '11px', color: host?.power ? '#2ea043' : '#888' }}>
              {host?.power ? '⚡ 5V Power ON' : '○ Power OFF'}
            </span>
          </h3>

          <div style={{ background: '#141311', border: '1px solid #2f2c25', borderRadius: '4px', padding: '10px', marginBottom: '10px', fontSize: '11px' }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '6px' }}>
              <strong>Port:</strong> <span>Port 2 (J11 USB-C Receptacle)</span>
            </div>
            <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '6px' }}>
              <strong>Power Switch:</strong> <span>TPS2051C (U17, GPIO 39)</span>
            </div>
            <div style={{ display: 'flex', justifyContent: 'space-between', marginBottom: '6px' }}>
              <strong>Overcurrent Status:</strong>
              <span style={{ color: host?.fault ? '#e06c75' : '#2ea043', fontWeight: 'bold' }}>
                {host?.fault ? '⚠ FAULT / OVERCURRENT' : '✔ Normal (OK)'}
              </span>
            </div>
            <div style={{ display: 'flex', justifyContent: 'space-between' }}>
              <strong>Connected Devices:</strong>
              <span style={{ color: (host?.keyboards || host?.mice || host?.gamepads) ? '#2ea043' : '#888' }}>
                {(() => {
                  const parts: string[] = []
                  if (host?.keyboards) parts.push(`${host.keyboards} Keyboard${host.keyboards > 1 ? 's' : ''}`)
                  if (host?.mice) parts.push(`${host.mice} Mouse`)
                  if (host?.gamepads) parts.push(`${host.gamepads} Gamepad${host.gamepads > 1 ? 's' : ''}`)
                  return parts.length ? parts.join(', ') : (host?.initialized ? 'None' : 'Stack Inactive')
                })()}
              </span>
            </div>
          </div>

          <div style={{ marginBottom: '10px' }}>
            <button
              type="button"
              className={host?.power ? 'btn-disk-action secondary' : 'btn-disk-action'}
              style={{ width: '100%', padding: '8px' }}
              onClick={handleToggleHostPower}
              disabled={togglingHost}
            >
              {togglingHost ? 'Updating Power...' : host?.power ? 'Turn Port 2 Power OFF' : '⚡ Turn Port 2 5V Power ON'}
            </button>
          </div>

          <div style={{ fontSize: '10px', color: '#7d776c' }}>
            Powers wired USB retro keyboards and gamepads plugged directly into Port 2 (J11). Controlled natively via ESP32 USB OTG host pins (GPIO 19/20) with thermal overcurrent protection.
          </div>
        </div>
      )}

      {activeTab === 'security' && (
        <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px', margin: '4px 0' }}>
          <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)', display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
            <span>🔑 Web API Token &amp; Authentication</span>
            {authLoading && <span style={{ fontSize: '11px', color: '#a8a29a' }}>Loading…</span>}
          </h3>

          <div style={{ background: '#141311', border: '1px solid #2f2c25', borderRadius: '4px', padding: '10px', marginBottom: '12px', fontSize: '11px', lineHeight: '1.6' }}>
            The Web API token protects board control and disk mounts over Wi-Fi.
            When <strong>Optional (Disabled)</strong>, any device on your local network can access the web interface without authentication.
            When <strong>Required (Enabled)</strong>, HTTP and WebSocket requests must present this 4-character code.
            (The USB serial console is always unrestricted).
          </div>

          {/* Toggle for Token Requirement */}
          <div style={{
            display: 'flex', alignItems: 'center', justifyContent: 'space-between',
            background: '#22201c', padding: '10px 12px', borderRadius: '4px', marginBottom: '12px',
            border: '1px solid #38342c'
          }}>
            <div>
              <div style={{ fontSize: '12px', fontWeight: 'bold', color: 'var(--ink)' }}>Require Web API Token</div>
              <div style={{ fontSize: '10px', color: authRequired ? '#a3be8c' : '#d08770' }}>
                {authRequired ? '● Currently REQUIRED for all network access' : '○ Currently OPTIONAL (open local access)'}
              </div>
            </div>
            <label style={{ position: 'relative', display: 'inline-block', width: '44px', height: '24px', cursor: 'pointer' }}>
              <input
                type="checkbox"
                checked={authRequired}
                onChange={(e) => void setAuthOnBoard(e.target.checked)}
                disabled={!connected}
                style={{ opacity: 0, width: 0, height: 0 }}
              />
              <span style={{
                position: 'absolute', top: 0, left: 0, right: 0, bottom: 0,
                backgroundColor: authRequired ? '#2ea043' : '#444',
                borderRadius: '24px', transition: '.3s',
              }}>
                <span style={{
                  position: 'absolute', content: '""', height: '18px', width: '18px',
                  left: authRequired ? '22px' : '3px', bottom: '3px',
                  backgroundColor: '#fff', borderRadius: '50%', transition: '.3s',
                }} />
              </span>
            </label>
          </div>

          {/* Token input */}
          <div style={{ marginBottom: '10px' }}>
            <label style={{ display: 'block', fontSize: '11px', color: '#a8a29a', marginBottom: '4px' }}>
              4-Character Token (alphanumeric):
            </label>
            <div style={{ display: 'flex', gap: '8px' }}>
              <input
                type="text"
                value={tokenDraft}
                maxLength={4}
                onChange={(e) => setTokenDraft(e.target.value.toUpperCase().replace(/[^0-9A-Z]/g, ''))}
                placeholder="4 chars (e.g. 3FBV)"
                spellCheck={false}
                autoComplete="off"
                style={{
                  flex: 1, padding: '8px 12px', background: '#000', color: '#88c0d0',
                  border: '1px solid #555', borderRadius: '4px', fontFamily: 'monospace', fontSize: '16px',
                  fontWeight: 'bold', letterSpacing: '4px', textAlign: 'center'
                }}
              />
              <button
                type="button"
                className="btn-disk-action secondary"
                style={{ padding: '8px 12px', fontSize: '11px', whiteSpace: 'nowrap' }}
                onClick={() => void rotateToken()}
                title="Generate fresh random 4-character token"
              >
                🎲 Random
              </button>
            </div>
          </div>

          <div style={{ display: 'flex', gap: '8px', marginTop: '12px' }}>
            <button
              type="button"
              className="btn-disk-action"
              style={{ flex: 2, padding: '8px', fontWeight: 'bold' }}
              onClick={() => void saveAuthToBoard()}
              disabled={tokenDraft.trim().length !== 4 && tokenDraft.trim().length !== 0}
              title={tokenDraft.trim() ? 'Save this token on the board' : 'Empty: the board generates a token'}
            >
              {tokenDraft.trim() ? 'Save Token' : 'Generate Token'}
            </button>
            <button
              type="button"
              className="btn-disk-action secondary"
              style={{ flex: 1, padding: '8px' }}
              onClick={forgetToken}
            >
              Clear Browser
            </button>
          </div>

          {tokenMsg && (
            <div style={{ marginTop: '10px', fontSize: '11px', color: tokenMsg.startsWith('✔') ? '#2ea043' : tokenMsg.includes('…') ? '#a8a29a' : '#e06c75' }}>
              {tokenMsg}
            </div>
          )}

          <div style={{ fontSize: '10px', color: '#7d776c', marginTop: '12px', borderTop: '1px solid #2f2c25', paddingTop: '8px' }}>
            Tip: You can also configure authentication via the USB serial console using <code>auth status</code>, <code>auth on</code>, <code>auth off</code>, or <code>auth set &lt;token&gt;</code>.
          </div>
        </div>
      )}

      {/* TAB 5: PRESETS & BOOT */}
      {activeTab === 'boot' && (
        <div style={{ display: 'flex', flexDirection: 'column', gap: '8px' }}>
          <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px' }}>
            <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)' }}>🚀 Boot & System Controls</h3>

            <div style={{ marginBottom: '10px' }}>
              <div style={{ fontSize: '11px', color: '#888', marginBottom: '4px' }}>System Resets:</div>
              <div style={{ display: 'flex', gap: '6px' }}>
                <button
                  type="button"
                  className="btn-disk-action secondary"
                  style={{ flex: 1, padding: '5px' }}
                  onClick={onWarmReset}
                  title="Ctrl-Reset: Warm restart Apple //e execution"
                >
                  Warm Reset (Ctrl-Reset)
                </button>
                <button
                  type="button"
                  className="btn-disk-action secondary"
                  style={{ flex: 1, padding: '5px' }}
                  onClick={onColdBoot}
                  title="Cold Reset (Open-Apple Reset): Hardware reload and autoboot"
                >
                  Cold Reset (OA-Reset)
                </button>
              </div>
            </div>

            <div>
              <div style={{ fontSize: '11px', color: '#888', marginBottom: '4px' }}>Instant Boot Presets:</div>
              <div style={{ display: 'flex', gap: '6px' }}>
                {([['dos33', 'DOS 3.3'], ['prodos', 'ProDOS Floppy'], ['totalreplay', 'Total Replay HD']] as const)
                  .filter(([id]) => hasCard(profileInfo?.card_mask, PRESET_CARD[id]))
                  .map(([id, label]) => (
                    <button
                      key={id}
                      type="button"
                      className="btn-disk-action secondary"
                      style={{ flex: 1, padding: '5px' }}
                      onClick={() => onBootPreset(id)}
                    >
                      {label}
                    </button>
                  ))}
              </div>
            </div>
          </div>

          {/* Hardware Telemetry */}
          <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px', fontSize: '11px', color: '#aaa' }}>
            <h3 style={{ margin: '0 0 6px 0', fontSize: '13px', color: 'var(--ink)' }}>ℹ️ Hardware Telemetry</h3>
            <div><strong>Host MCU:</strong> ESP32-S3 (240 MHz Dual-Core, 16 MB Flash, 8 MB Octal PSRAM)</div>
            <div><strong>Apple FPGA:</strong> Gowin GW2A-LV18 (20K LUT, Tang Primer 20K SOM)</div>
            <div><strong>Master Clock:</strong> 14.31818 MHz (Bus PLL: 114.545 MHz, Pixel PLL: 135 MHz)</div>
            <div><strong>MicroSD Storage:</strong> Mainboard socket J_SD1 (1-bit SDMMC, FATFS @ /sdcard)</div>
            <div><strong>RTC:</strong> DS3231MZ (I2C) with NTP Network Synchronization</div>
            {config?.free_heap && (
              <div><strong>ESP32 Free Memory:</strong> {(config.free_heap / 1024).toFixed(1)} KB Heap | {(config.psram_size / (1024 * 1024)).toFixed(0)} MB PSRAM</div>
            )}
          </div>
        </div>
      )}

      {/* TAB: CPU SPEED (TURBO) */}
      {activeTab === 'speed' && (
        <div style={{ display: 'flex', flexDirection: 'column', gap: '8px' }}>
          <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px' }}>
            <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)' }}>⚡ CPU Speed (Turbo)</h3>

            <div style={{ marginBottom: '10px' }}>
              <label style={{ display: 'block', fontSize: '11px', color: '#888', marginBottom: '4px' }}>Machine speed</label>
              <select
                value={config?.speed ?? 0}
                disabled={!connected || speedAbsent}
                onChange={(e) => void setVideoSetting({ speed: Number(e.target.value) })}
                style={{
                  width: '100%',
                  background: '#141210',
                  color: 'var(--ink)',
                  border: '1px solid #554e41',
                  borderRadius: '4px',
                  padding: '5px',
                  fontSize: '12px',
                }}
              >
                {CPU_SPEEDS.map((s) => (
                  <option key={s.value} value={s.value}>
                    {s.label}
                  </option>
                ))}
              </select>
            </div>

            <label
              style={{
                display: 'flex',
                alignItems: 'center',
                gap: '8px',
                fontSize: '12px',
                color: 'var(--ink)',
                marginBottom: '10px',
                cursor: connected ? 'pointer' : 'default',
              }}
            >
              <input
                type="checkbox"
                checked={config?.slow_disk ?? true}
                disabled={!connected || speedAbsent}
                onChange={(e) => void setVideoSetting({ slow_disk: e.target.checked })}
              />
              <span>Drop to 1.023 MHz while the Disk II motor runs (and for a second after)</span>
            </label>

            <div style={{ fontSize: '11px', color: '#aaa' }}>
              {config?.speed_known !== true
                ? 'Waiting for the FPGA…'
                : speedAbsent
                  ? 'This FPGA image has no CPU speed register (0x49), so the machine stays at 1.023 MHz'
                  : `FPGA reports: ${cpuSpeedShort(config?.speed_echo)}${config?.slow_disk_echo ? ', slow for the drive' : ''}`}
            </div>

            <div style={{ marginTop: '6px', fontSize: '10px', color: '#7d776c' }}>
              Slot and $C0xx cycles, PHI2 to the expansion slots and the Z-80 stay at Apple timing
              whatever this says, so cards and disk controllers keep working. Software that
              measures the CPU (most games) sees the speed it started at: reset after changing it.
            </div>
          </div>

          <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px' }}>
            <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)' }}>🧠 RamWorks III Memory</h3>

            <div style={{ marginBottom: '6px' }}>
              <label style={{ display: 'block', fontSize: '11px', color: '#888', marginBottom: '4px' }}>Extended 80-column auxiliary RAM</label>
              <select
                value={config?.ramworks ?? '16MB'}
                disabled={!connected}
                onChange={(e) => void setVideoSetting({ ramworks: e.target.value })}
                style={{
                  width: '100%',
                  background: '#141210',
                  color: 'var(--ink)',
                  border: '1px solid #554e41',
                  borderRadius: '4px',
                  padding: '5px',
                  fontSize: '12px',
                }}
              >
                {RAMWORKS_SIZES.map((r) => (
                  <option key={r.value} value={r.value}>
                    {r.label}
                  </option>
                ))}
              </select>
            </div>

            <div style={{ fontSize: '10px', color: '#7d776c' }}>
              Masks $C073 bank writes to the selected size so AppleWorks, ProDOS /RAM, and demos
              detect the configured memory capacity. Reset the Apple //e after changing size.
            </div>
          </div>
        </div>
      )}

      {/* TAB 6: HDMI VIDEO */}
      {activeTab === 'video' && (
        <div style={{ display: 'flex', flexDirection: 'column', gap: '8px' }}>
          <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px' }}>
            <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)' }}>📺 HDMI Video Output</h3>

            <div style={{ marginBottom: '10px' }}>
              <label style={{ display: 'block', fontSize: '11px', color: '#888', marginBottom: '4px' }}>Video mode</label>
              <select
                value={config?.video ?? 'off'}
                disabled={!connected}
                onChange={(e) => void setVideoSetting({ video: e.target.value })}
                style={{
                  width: '100%',
                  background: '#141210',
                  color: 'var(--ink)',
                  border: '1px solid #554e41',
                  borderRadius: '4px',
                  padding: '5px',
                  fontSize: '12px',
                }}
              >
                {VIDEO_MODES.map((mode) => (
                  <option key={mode.value} value={mode.value}>
                    {mode.label}
                  </option>
                ))}
              </select>
            </div>

            <div>
              <label style={{ display: 'block', fontSize: '11px', color: '#888', marginBottom: '4px' }}>Scanlines</label>
              <select
                value={config?.scanlines ?? 0}
                disabled={!connected}
                onChange={(e) => void setVideoSetting({ scanlines: Number(e.target.value) })}
                style={{
                  width: '100%',
                  background: '#141210',
                  color: 'var(--ink)',
                  border: '1px solid #554e41',
                  borderRadius: '4px',
                  padding: '5px',
                  fontSize: '12px',
                }}
              >
                {SCANLINE_LEVELS.map((level) => (
                  <option key={level} value={level}>
                    {scanlineLabel(level)}
                  </option>
                ))}
              </select>
            </div>

            <div style={{ marginTop: '10px', fontSize: '11px', color: '#aaa' }}>
              {config?.hdmi_video === 'absent'
                ? 'HDMI is not reporting a video setting (this FPGA image has no video register)'
                : config?.hdmi_video && config.hdmi_video !== 'unknown'
                  ? `HDMI reports: ${videoModeShort(config.hdmi_video)}, ${scanlineLabel(config.hdmi_scanlines)}`
                  : 'Waiting for the FPGA…'}
            </div>

            <div style={{ marginTop: '6px', fontSize: '10px', color: '#7d776c' }}>
              HDMI output only. The Screen pane always shows the sharp picture.
            </div>
          </div>

          <div style={{ background: '#1c1a17', border: '1px solid #38342c', borderRadius: '6px', padding: '12px' }}>
            <h3 style={{ margin: '0 0 8px 0', fontSize: '13px', color: 'var(--ink)' }}>🔊 Audio Output</h3>

            <label
              style={{
                display: 'flex',
                alignItems: 'center',
                gap: '8px',
                fontSize: '12px',
                color: 'var(--ink)',
                marginBottom: '10px',
                cursor: connected ? 'pointer' : 'default',
              }}
            >
              <input
                type="checkbox"
                checked={config?.drive_sound ?? true}
                disabled={!connected}
                onChange={(e) => void setVideoSetting({ drive_sound: e.target.checked })}
              />
              <span>Disk II drive sound (stepper &amp; Track 0 clatter)</span>
            </label>

            <label
              style={{
                display: 'flex',
                alignItems: 'center',
                gap: '8px',
                fontSize: '12px',
                color: 'var(--ink)',
                marginBottom: '10px',
                cursor: connected ? 'pointer' : 'default',
              }}
            >
              <input
                type="checkbox"
                checked={config?.analog_audio ?? true}
                disabled={!connected}
                onChange={(e) => void setVideoSetting({ analog_audio: e.target.checked })}
              />
              <span>Analog audio output (3.5mm jack / I2S DAC)</span>
            </label>

            <label
              style={{
                display: 'flex',
                alignItems: 'center',
                gap: '8px',
                fontSize: '12px',
                color: 'var(--ink)',
                cursor: connected ? 'pointer' : 'default',
              }}
            >
              <input
                type="checkbox"
                checked={config?.hdmi_audio ?? true}
                disabled={!connected}
                onChange={(e) => void setVideoSetting({ hdmi_audio: e.target.checked })}
              />
              <span>HDMI audio output (TV / monitor)</span>
            </label>

            <div style={{ marginTop: '10px', fontSize: '10px', color: '#7d776c' }}>
              Settings are saved to flash and survive power cycles.
            </div>
          </div>
        </div>
      )}

      {/* TAB 8: FIRMWARE UPDATE */}
      {activeTab === 'update' && (
        <UpdateSection
          connected={connected}
          serialConnected={serialConnected}
          apiBase={apiBase}
          onDisconnect={onDisconnect}
          currentVersion={config?.version}
          currentProfile={profileInfo?.profile}
          chip={config?.chip}
          httpOta={config?.http_ota}
          externalBundleFile={builtBundleFile}
          onFlashingChange={setUpdating}
          onFlashed={() => void fetchStatus()}
        />
      )}
      </section>
    </div>
  )
}
