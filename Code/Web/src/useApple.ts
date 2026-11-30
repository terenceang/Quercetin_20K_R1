import { httpApi, usbApi, withToken, TOKEN_HINT } from './api.js'
import { WsLink } from './ws-link.js'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { AppleStream } from './stream.js'
import { PKT_BTN_PB0, encodeGamepad, encodeKey, encodeKeysUp, encodeMouse, encodeReset, saysDrivesChanged } from './protocol.js'
import { SerialLink, serialSupported, BAUD } from './serial-link.js'
import { getFile, putFile } from './transfer.js'
import { resolve } from './keymap.js'
import { PREF_AUTOCONNECT, PREF_TRANSPORT, getSavedBool, setSavedBool, getSavedString, setSavedString } from './prefs.js'
import type { CardStatus } from './disk.js'
import { wozToDsk } from './woz.js'
import { prepareCardFile } from './card.js'
import type { DirEntry } from './fat32.js'

/** A file on the SD card (hosted on ESP32 /sdcard/Disks). */
export type CardFile = Partial<DirEntry> & {
  name: string
  short: string
  size: number
  wozVersion?: 1 | 2
  fragmented?: boolean
}

export interface CardState {
  files: CardFile[]
  /** The file A2CONFIG.TXT puts in each drive, S6D1 S6D2 S7D1 S7D2 (null: none, or not on the card). */
  drives: (CardFile | null)[]
  configError: string | null
  status: CardStatus
}

export type ConnState =
  | 'idle'
  | 'opening'
  | 'open-unchecked'
  | 'probing'
  | 'open'
  | 'wrong-port'
  | 'error'

export type Transport = 'serial' | 'network'

export interface Conn {
  state: ConnState
  /** Where we are plugged in, for the status bar. */
  detail: string | null
  transport: Transport | null
  error: string | null
}

export interface SerialState {
  kind: 'serial'
  state: ConnState
  detail: string | null
}

export interface Link {
  kind: 'serial' | 'network'
  onBytes: (b: Uint8Array) => void
  onState?: (s: SerialState) => void
  write: (b: Uint8Array | number[]) => void
  describe: () => string
  open: (opts?: { verify?: boolean }) => Promise<string>
  close: (opts?: { preserveState?: boolean }) => Promise<void>
}

/** The events stream.js emits, mirroring the wire the firmware sends. */
type AppleEvent =
  | { t: 'bell' }
  | { t: 'ssc'; b: number }
  | { t: 'sscst'; dtr: boolean; baud: number }
  | { t: 'prn'; b: number }
  | { t: 'api'; id: number; status: number; type: string; len: number; crc: number; headers: Record<string, string>; data: Uint8Array }
  | {
      t: 'screen'
      text: boolean
      page2: boolean
      mixed: boolean
      hires: boolean
      dhires?: boolean
      col80?: boolean
      pll: boolean
      partial?: boolean
      page: Uint8Array
      image: Uint8Array
      mime: string
    }

function appendPrinterText(prev: string, bytes: Iterable<number>): string {
  let out = prev
  for (const b of bytes) {
    const ch = b & 0x7f
    if (ch === 0x0d) out += '\n'
    else if (ch === 0x0a) {
      if (!out.endsWith('\n')) out += '\n'
    } else if (ch === 0x0c) out += '\n\n--- FORM FEED ---\n\n'
    else if (ch === 0x08) out = out.slice(0, -1)
    else if (ch >= 0x20 || ch === 0x09) out += String.fromCharCode(ch)
  }
  return out
}

export interface Screen {
  text: boolean
  page2: boolean
  mixed: boolean
  hires: boolean
  dhires: boolean
  col80: boolean
  pll: boolean
  partial: boolean
  page: Uint8Array // the text page, for Copy Text; empty over the network
  image: Uint8Array // the capture engine's PNG or BMP
  mime: string
  at: number
}

export interface DiskProgress {
  drive: 7 // the TF card: every drive's disk is a file on it
  phase: 'uploading' | 'downloading'
  percent: number
  detail: string
}

const MAX_LINES = 4000

const IDLE: Conn = { state: 'idle', detail: null, transport: null, error: null }

export function useApple() {
  const link = useRef<Link | null>(null)

  const [printerText, setPrinterText] = useState('')
  const [printerRaw, setPrinterRaw] = useState('')

  const clearPrinter = useCallback(async () => {
    setPrinterText('')
    setPrinterRaw('')
    try {
      if (api.current) {
        await api.current.call('POST', '/api/printer/clear', {})
      }
    } catch {
      // ignore
    }
  }, [])
  const stream = useRef(new AppleStream())
  const api = useRef<any>(null) // api.js: the same call() whichever link is up
  const cardSoon = useRef<ReturnType<typeof setTimeout> | null>(null)

  const [conn, setConn] = useState<Conn>(IDLE)
  const [lines, setLines] = useState<string[]>([])
  const [firmwareVersion, setFirmwareVersion] = useState<string | null>(null)
  const [screen, setScreen] = useState<Screen | null>(null)
  const [busy, setBusy] = useState(false)
  const [canSerial, setCanSerial] = useState(false)

  useEffect(() => setCanSerial(serialSupported()), [])

  const applyDisksData = useCallback((disksData: any, libData: any[]) => {
    const rawFiles = Array.isArray(libData) ? libData : []
    const files: CardFile[] = rawFiles.map((f: any) => {
      const name = typeof f === 'string' ? f : f.name
      const size = typeof f === 'object' && f.size ? f.size : (name.toLowerCase().endsWith('.woz') ? 143360 : 33554432)
      return {
        name,
        short: name.toUpperCase().slice(0, 11),
        size,
        fragmented: false,
      }
    })

    const getDriveFile = (drvObj: any): CardFile | null => {
      if (!drvObj || !drvObj.mounted || !drvObj.path) return null
      const baseName = drvObj.path.split('/').pop() || ''
      const found = files.find((f) => f.name.toLowerCase() === baseName.toLowerCase())
      if (found) return found
      return {
        name: baseName,
        short: baseName.toUpperCase().slice(0, 11),
        size: drvObj.bytes || (drvObj.blocks ? drvObj.blocks * 512 : 143360),
        fragmented: false,
      }
    }

    const drives: (CardFile | null)[] = [
      getDriveFile(disksData?.s6d1),
      getDriveFile(disksData?.s6d2),
      getDriveFile(disksData?.s7d1),
      getDriveFile(disksData?.s7d2),
    ]

    // /api/disks now reports these instead of the UI inventing them: `failed` per
    // drive (a file A2CONFIG.TXT names but that would not mount) and `config_ok`.
    const configOk = disksData?.config_ok !== false
    const status: CardStatus = {
      present: [
        Boolean(disksData?.s6d1?.mounted),
        Boolean(disksData?.s6d2?.mounted),
        Boolean(disksData?.s7d1?.mounted),
        Boolean(disksData?.s7d2?.mounted),
      ],
      fail: [
        Boolean(disksData?.s6d1?.failed),
        Boolean(disksData?.s6d2?.failed),
        Boolean(disksData?.s7d1?.failed),
        Boolean(disksData?.s7d2?.failed),
      ],
      fsOk: configOk,
      busy: false,
      loading: false,
      error: null,
    }

    setCard({ files, drives, configError: configOk ? null : 'A2CONFIG.TXT could not be read', status })
  }, [])


  // --- one place that turns bytes into everything the UI shows -----------
  const onBytes = useCallback(
    (bytes: Uint8Array) => {
      // stream.js is plain JS so node --test can drive it; the event shapes are
      // a discriminated union on `t`, cast once here rather than throughout.
      const { text, events } = stream.current.push(bytes) as {
        text: string[]
        events: AppleEvent[]
      }
      if (text.length) {
        setLines((l) => [...l, ...text].slice(-MAX_LINES))
        for (const line of text) {
          // A boot, or another client: re-read once the burst of lines is over.
          // The markers are wire text, defined in protocol.js.
          if (saysDrivesChanged(line)) {
            if (cardSoon.current) clearTimeout(cardSoon.current)
            cardSoon.current = setTimeout(() => void cardRef.current().catch(() => {}), 500)
          }
        }
      }
      let prnRawDelta = ''
      const prnBytes: number[] = []
      for (const e of events) {
        switch (e.t) {
          case 'screen':
            setScreen({
              text: e.text,
              page2: e.page2,
              mixed: e.mixed,
              hires: e.hires,
              dhires: Boolean(e.dhires),
              col80: Boolean(e.col80),
              pll: e.pll,
              partial: Boolean(e.partial),
              page: e.page,
              image: e.image,
              mime: e.mime,
              at: Date.now(),
            })
            break
          case 'api':
            api.current?.deliver(e)
            break
          case 'bell':
            // Counted only for the tests; the UI does not surface it.
            break
          case 'prn': {
            const rawByte = e.b & 0xff
            prnRawDelta += String.fromCharCode(rawByte)
            prnBytes.push(rawByte)
            break
          }
          default:
            break
        }
      }
      if (prnBytes.length > 0) {
        setPrinterRaw((prev) => prev + prnRawDelta)
        setPrinterText((prev) => appendPrinterText(prev, prnBytes))
      }
    },
    [],
  )

  useEffect(() => {
    return () => {
      if (cardSoon.current) {
        clearTimeout(cardSoon.current)
        cardSoon.current = null
      }
      api.current?.abort?.()
      api.current = null
      void link.current?.close()
      link.current = null
    }
  }, [])

  const store = useMemo(() => {
    try {
      return typeof localStorage !== 'undefined' ? localStorage : null
    } catch {
      return null
    }
  }, [])

  const attach = useCallback(
    (l: Link) => {
      api.current?.abort?.()
      void link.current?.close()
      link.current = l
      if (!(l instanceof WsLink)) api.current = usbApi((b: Uint8Array) => link.current?.write(b))
      l.onBytes = onBytes
      let last = ''
      l.onState = (s: SerialState) => {
        if (s.state === 'error' || s.state === 'idle' || s.state === 'wrong-port') {
          api.current?.abort?.()
        }
        // Every change of link state goes into the console too, timestamped, so a
        // drop is visible (and when) rather than only a flicker of the status bar.
        if (s.state !== last && s.state !== 'opening') {
          const why = s.detail ? ` (${s.detail})` : ''
          const what = s.state === 'open' ? `connected via ${l.describe?.() ?? 'link'}`
            : s.state === 'error' ? `connection lost${why}` : `${s.state}${why}`
          setLines((x) => [...x, `[${new Date().toLocaleTimeString()}] ${what}`].slice(-MAX_LINES))
        }
        last = s.state
        setConn({
          state: s.state,
          detail: s.detail,
          transport: l instanceof WsLink ? 'network' : 'serial',
          error: s.state === 'error' ? s.detail : null,
        })
      }
    },
    [onBytes],
  )

  /**
   * Plug the board straight into this browser. Must come from a click, because
   * Web Serial's device picker only opens from a user gesture.
   */
  const connectSerial = useCallback(
    async (opts?: { verify?: boolean; port?: unknown; forcePicker?: boolean }) => {
      let targetPort = opts?.port
      const serial = typeof navigator !== 'undefined' ? (navigator as any).serial : null
      if (!targetPort && !opts?.forcePicker && serial && typeof serial.getPorts === 'function') {
        try {
          const ports = await serial.getPorts()
          if (ports && ports.length > 0) {
            targetPort = ports[0]
          }
        } catch {}
      }

      const l = new SerialLink() as unknown as Link
      attach(l)
      setConn({ state: 'opening', detail: null, transport: 'serial', error: null })
      const result = await (l as any).open({ ...opts, port: targetPort })
      if (result === 'ok') {
        setSavedBool(store, PREF_AUTOCONNECT, true)
        setSavedString(store, PREF_TRANSPORT, 'serial')
      }
      return result
    },
    [attach, store],
  )

  /**
   * Reconnect without a click: Chrome remembers ports the user has granted
   * (across refresh and restart) and getPorts() returns them with no gesture.
   * The debugger handshake still picks the FT2232's UART channel out of them.
   * Runs on load and whenever a granted board is plugged in or powered up.
   */
  const autoBusy = useRef(false)
  const autoConnect = useCallback(async () => {
    const serial = typeof navigator !== 'undefined' ? (navigator as any).serial : null
    if (!serialSupported(serial) || !getSavedBool(store, PREF_AUTOCONNECT, true)) return
    if (getSavedString(store, PREF_TRANSPORT, 'serial') === 'network') return   // last time was Wi-Fi
    const st = () => (link.current as any)?.state
    // One run at a time: StrictMode mounts twice and the connect event can fire
    // mid-probe, and two opens of the same port make the second one fail.
    if (autoBusy.current) return
    if (link.current && !['idle', 'error', 'wrong-port'].includes(st())) return
    autoBusy.current = true
    try {
      // A refresh races the old page's hold on the port, which Chrome releases a
      // moment after the document goes: a failed open is retried before it is believed.
      for (let attempt = 0; attempt < 4; attempt++) {
        for (const port of await serial.getPorts()) {
          if ((await connectSerial({ port })) === 'ok') return
        }
        if (st() !== 'error') break
        await new Promise((r) => setTimeout(r, 1000))
      }
      // Leave a failure on screen (a port another tab holds says so); only no ports at all is quiet.
      if (st() !== 'open' && st() !== 'error' && st() !== 'wrong-port') setConn(IDLE)
    } finally {
      autoBusy.current = false
    }
  }, [connectSerial, store])

  useEffect(() => {
    const serial = typeof navigator !== 'undefined' ? (navigator as any).serial : null
    if (!serialSupported(serial)) return
    void autoConnect()
    serial.addEventListener('connect', autoConnect)
    return () => serial.removeEventListener('connect', autoConnect)
  }, [autoConnect])

  const connectWithoutVerify = useCallback(async () => {
    await connectSerial({ verify: false })
  }, [connectSerial])

  const [targetIp, setTargetIp] = useState<string>(() => {
    if (typeof window !== 'undefined' && window.location.protocol === 'http:' && !['localhost', '127.0.0.1'].includes(window.location.hostname)) {
      return window.location.host
    }
    try {
      return (typeof localStorage !== 'undefined' && localStorage.getItem('q2e_target_ip')) || '192.168.4.1'
    } catch {
      return '192.168.4.1'
    }
  })

  const apiBase = useMemo(() => {
    const cleanIp = targetIp.trim()
    if (!cleanIp) return ''
    const base = cleanIp.startsWith('http://') || cleanIp.startsWith('https://') ? cleanIp : `http://${cleanIp}`
    return base.replace(/\/+$/, '')
  }, [targetIp])

  const connectIp = useCallback(
    async (ip: string) => {
      const cleanIp = ip.trim()
      const base = cleanIp.startsWith('http://') || cleanIp.startsWith('https://') ? cleanIp : `http://${cleanIp}`
      const cleanBase = base.replace(/\/+$/, '')
      const web = httpApi(cleanBase)

      setConn({ state: 'opening', detail: cleanIp, transport: 'network', error: null })
      try {
        const res = await web.call('GET', '/api/status', undefined, 3000)
        if (!res.ok) {
          const error = res.status === 401 ? TOKEN_HINT : `HTTP ${res.status}`
          setConn({ state: 'error', detail: `HTTP ${res.status}`, transport: 'network', error })
          return res.status === 401 ? 'denied' : 'error'   // denied: retrying will not help
        }
        setTargetIp(cleanIp)
        try {
          store?.setItem('q2e_target_ip', cleanIp)
        } catch { /* private mode */ }
        setSavedBool(store, PREF_AUTOCONNECT, true)
        setSavedString(store, PREF_TRANSPORT, 'network')
        const l = new WsLink(withToken(`${cleanBase.replace(/^http/, 'ws')}/api/live`), cleanIp)
        attach(l as unknown as Link)
        api.current = web
        return await l.open()
      } catch (err: any) {
        const error = err?.name === 'TimeoutError' ? `No answer from ${cleanIp}` : `Can't reach ${cleanIp}`
        setConn({ state: 'error', detail: cleanIp, transport: 'network', error })
        return 'error'
      }
    },
    [attach, store]
  )

  // Reconnect by IP on load when that is how it was last connected (or the board
  // served this page), and keep trying while the board is off or rebooting.  Stops
  // on Disconnect, or once another connection (USB) has been made.
  useEffect(() => {
    const here = typeof window !== 'undefined' ? window.location : null
    const fromBoard = here && here.protocol === 'http:' && !['localhost', '127.0.0.1'].includes(here.hostname)
    let savedIp: string | null = null
    try {
      savedIp = store?.getItem('q2e_target_ip') ?? null
    } catch { /* private mode */ }
    const ip = fromBoard ? here.host
      : getSavedString(store, PREF_TRANSPORT, 'serial') === 'network' ? savedIp : null
    if (!ip) return
    let stop = false
    const wanted = () =>
      !stop && getSavedBool(store, PREF_AUTOCONNECT, true) &&
      (fromBoard || getSavedString(store, PREF_TRANSPORT, 'serial') === 'network') &&
      (link.current as any)?.state !== 'open'
    void (async () => {
      while (wanted()) {
        const r = await connectIp(ip)
        if (r === 'ok' || r === 'denied') return
        await new Promise((r) => setTimeout(r, 3000))
      }
    })()
    return () => {
      stop = true
    }
  }, [connectIp, store])

  const disconnect = useCallback(async () => {
    api.current?.abort?.()
    api.current = null
    setFirmwareVersion(null)
    setSavedBool(store, PREF_AUTOCONNECT, false) // an explicit Disconnect sticks across refresh
    await link.current?.close()
    link.current = null
    setConn(IDLE)
    setLines((x) => [...x, `[${new Date().toLocaleTimeString()}] disconnected (by you)`].slice(-MAX_LINES))
  }, [store])

  const send = useCallback(
    (bytes: number[] | Uint8Array) => {
      if (conn.state !== 'open') return
      link.current?.write(bytes)
    },
    [conn.state]
  )

  const queryFirmware = useCallback(async () => {
    if (conn.state !== 'open' || !api.current) return
    setFirmwareVersion(null)
    try {
      const res = await api.current.call('GET', '/api/status', undefined, 5000)
      setFirmwareVersion(res.json().fw ?? 'Legacy')
    } catch {
      setFirmwareVersion('Legacy') // older firmware has no API
    }
  }, [conn.state])

  // When connected, query the firmware version from the board
  useEffect(() => {
    if (conn.state !== 'open') return
    // Allow connection handshake and resume notice to fully settle before querying
    const timer = setTimeout(queryFirmware, 800)
    return () => clearTimeout(timer)
  }, [conn.state, queryFirmware])

  /** A keypress: resolve it through the keymap and put it on the wire. */
  const pressKey = useCallback(
    (id: string, mods: { shift?: boolean; caps?: boolean; ctrl?: boolean }, buttons: number) => {
      const code = resolve(id, mods)
      if (code === null) return
      send(encodeKey(code, buttons))
    },
    [send],
  )

  /** The RESET key. The //e's RESET line is CONTROL-gated, so only a press made
   *  with CONTROL down asserts it; a release is always sent. */
  const resetKey = useCallback(
    (down: boolean, buttons: number) => {
      send(encodeReset(down, buttons))
    },
    [send],
  )

  /** Cold start: uses Copper's canonical a2_reset_cold() (Q2E_CMD_SYS_RUN, clearing $03F2-$03F4). */
  const coldBoot = useCallback(() => {
    if (api.current) {
      void api.current.call('POST', '/api/system/reset?async=1', { action: 'cold' }).catch(() => {})
      return
    }
    setTimeout(() => send(encodeReset(true, PKT_BTN_PB0)), 0)
    setTimeout(() => send(encodeReset(false, PKT_BTN_PB0)), 300)
    setTimeout(() => send(encodeReset(false, 0)), 350)
  }, [send])

  /** All character keys are up: drops the //e's any-key-down line ($C010 bit 7). */
  const releaseKeys = useCallback(() => {
    send(encodeKeysUp())
  }, [send])

  /** The picture and its mode from the board's capture engine. The //e keeps running. */
  const captureScreen = useCallback(() => {
    if (!api.current) return
    setBusy(true)
    void (async () => {
      try {
        const modeRes = await api.current.call('GET', '/api/screen')
        const img = await api.current.call('GET', '/api/screen/capture')
        if (!img.ok || !modeRes.ok) return
        const m = modeRes.json()
        setScreen({
          text: m.is_text,
          page2: m.page === 2,
          mixed: m.is_mixed,
          hires: m.is_hires,
          dhires: m.is_dhires,
          col80: m.is_80col,
          // /api/screen reports the FPGA's DDR3-ready bit; it used to be hard
          // coded true here, so the indicator claimed "locked" on a dead board.
          pll: m.ddr_ready === true,
          partial: img.header('X-Capture-Partial') === '1',
          page: new Uint8Array(0),
          image: img.data,
          mime: img.type,
          at: Date.now(),
        })
      } catch {
        // the board went away: the last picture stays up
      } finally {
        setBusy(false)
      }
    })()
  }, [])

  /** The text page as 24 lines, for Copy Text. */
  const readScreenText = useCallback(async () => {
    if (!api.current) throw new Error('Not connected to the board')
    const res = await api.current.call('GET', '/api/screen/text')
    if (!res.ok) throw new Error(`HTTP ${res.status}`)
    return res.text().split('\n').map((l: string) => l.trimEnd()).join('\n').trimEnd()
  }, [])

  const setPaddles = useCallback(
    (buttons: number, x: number, y: number) => send(encodeGamepad(buttons, x, y)),
    [send],
  )

  const sendMouse = useCallback(
    (buttons: number, dx: number, dy: number) => send(encodeMouse(buttons, dx, dy)),
    [send],
  )

  const reconnect = useCallback(() => {
    if (conn.transport === 'network') void connectIp(targetIp)
    else void connectSerial({ forcePicker: true })
  }, [connectSerial, connectIp, conn.transport, targetIp])

  const [diskProgress, setDiskProgress] = useState<DiskProgress | null>(null)
  const [diskError, setDiskError] = useState<string | null>(null)

  const cardRef = useRef<() => Promise<void>>(async () => {})
  useEffect(() => {
    if (conn.state !== 'open') return
    // Read the card's file list as soon as the link is up.
    void cardRef.current().catch(() => {})
  }, [conn.state])

  // The cards this FPGA image has (/api/profile card_mask, cards.js); null until read.
  const [cardMask, setCardMask] = useState<number | null>(null)
  useEffect(() => {
    if (conn.state !== 'open') {
      setCardMask(null)
      return
    }
    let live = true
    api.current
      ?.call('GET', '/api/profile')
      .then((res: any) => {
        const m = res.ok ? res.json().card_mask : undefined
        if (live && typeof m === 'number') setCardMask(m)
      })
      .catch(() => {}) // older firmware: no route, everything stays shown

    api.current
      ?.call('GET', '/api/printer')
      .then((res: any) => {
        if (!live || !res.ok) return
        const data = res.json()
        if (data && typeof data.text === 'string' && data.text.length > 0) {
          setPrinterRaw(data.text)
          const codes = new Array<number>(data.text.length)
          for (let i = 0; i < data.text.length; i++) codes[i] = data.text.charCodeAt(i)
          setPrinterText(appendPrinterText('', codes))
        }
      })
      .catch(() => {})
    return () => {
      live = false
    }
  }, [conn.state])

  /** Any route on the board, over whichever link is up. */
  const call = useCallback((method: string, path: string, body?: unknown, timeoutMs?: number) => {
    if (!api.current) return Promise.reject(new Error('Not connected to the board'))
    return api.current.call(method, path, body, timeoutMs)
  }, [])

  /** The same, for an answer that has to be good: a refusal becomes an error with the board's words. */
  const must = useCallback(
    async (method: string, path: string, body?: unknown) => {
      const res = await call(method, path, body)
      if (!res.ok) {
        if (res.status === 401) throw new Error(TOKEN_HINT)
        let message = `The board answered ${res.status}`
        try { message = res.json().message ?? message } catch { /* not JSON */ }
        throw new Error(message)
      }
      return res
    },
    [call],
  )

  /**
   * A route the board can defer (a2_web_input.c: ?async=1). The answer is 202
   * and a job id, and /api/status reports when it finished. Mounting a 32 MB
   * image or a boot preset used to hold the board's only HTTP task for minutes;
   * this keeps the status poll alive while it runs. A board that answers 200 is
   * an older firmware doing the work inline, so nothing here breaks on one.
   */
  const mustJob = useCallback(
    async (method: string, path: string, body?: unknown) => {
      const res = await call(method, `${path}${path.includes('?') ? '&' : '?'}async=1`, body)
      if (!res.ok) {
        if (res.status === 401) throw new Error(TOKEN_HINT)
        let message = `The board answered ${res.status}`
        try { message = res.json().message ?? message } catch { /* not JSON */ }
        throw new Error(message)
      }
      if (res.status !== 202) return res
      let job = 0
      try { job = res.json().job ?? 0 } catch { /* not JSON */ }
      const deadline = Date.now() + 180000
      for (;;) {
        await new Promise((r) => setTimeout(r, 250))
        const st = await must('GET', '/api/status')
        const j = st.json().job ?? {}
        if (j.id >= job && j.state === 'done') {
          if (j.status && (j.status < 200 || j.status >= 300)) throw new Error(`The board refused it (${j.status})`)
          return res
        }
        if (Date.now() > deadline) throw new Error('The board is still working on it')
      }
    },
    [call, must],
  )

  const [card, setCard] = useState<CardState | null>(null)
  const [cardBusy, setCardBusy] = useState(false)

  const refreshCard = useCallback(async () => {
    setCardBusy(true)
    setDiskError(null)
    try {
      const disks = await must('GET', '/api/disks')
      const library = await must('GET', '/api/disks/library')
      applyDisksData(disks.json(), library.json())
    } catch (err: any) {
      setDiskError(err?.message ?? String(err))
    } finally {
      setCardBusy(false)
    }
  }, [must, applyDisksData])
  cardRef.current = refreshCard

  const mountCard = useCallback(
    async (d: number, f: CardFile | null) => {
      setCardBusy(true)
      setDiskError(null)
      const slot = d < 2 ? 6 : 7
      const drive = (d % 2) + 1
      try {
        if (f === null) await mustJob('POST', '/api/disks/unmount', { slot, drive })
        else {
          const path = f.name.startsWith('/') ? f.name : `/sdcard/Disks/${f.name}`
          await mustJob('POST', '/api/disks/mount', { slot, drive, path })
        }
        await refreshCard()
      } catch (err: any) {
        setDiskError(err?.message ?? String(err))
      } finally {
        setCardBusy(false)
      }
    },
    [mustJob, refreshCard],
  )

  const deleteFromCard = useCallback(
    async (f: CardFile) => {
      setCardBusy(true)
      setDiskError(null)
      try {
        await must('DELETE', `/api/disks/file?name=${encodeURIComponent(f.name)}`)
        await refreshCard()
      } catch (err: any) {
        setDiskError(err?.message ?? String(err))
      } finally {
        setCardBusy(false)
      }
    },
    [must, refreshCard],
  )

  const uploadToCard = useCallback(
    async (file: File) => {
      setCardBusy(true)
      setDiskError(null)
      setDiskProgress({
        drive: 7,
        phase: 'uploading',
        percent: 0,
        detail: `Uploading ${file.name} to ESP32 /sdcard/Disks...`,
      })
      try {
        // Slot 6 streams WOZ only, so a floppy image is converted first.
        const { name, data } = prepareCardFile(file.name, new Uint8Array(await file.arrayBuffer()))
        if (api.current?.upload) {
          await api.current.upload(name, data, (sent: number) =>
            setDiskProgress({
              drive: 7,
              phase: 'uploading',
              percent: Math.round((sent * 100) / data.length),
              detail: `Copying ${name} over Wi-Fi...`,
            }),
          )
        } else {
          await putFile(link.current as unknown as SerialLink, `/sdcard/Disks/${name}`, data, (sent: number) =>
            setDiskProgress({
              drive: 7,
              phase: 'uploading',
              percent: Math.round((sent * 100) / data.length),
              detail: `Copying ${name} over USB...`,
            }),
          )
        }
        await refreshCard()
        const made: CardFile = {
          name,
          short: name.toUpperCase().slice(0, 11),
          size: data.length,
          fragmented: false,
        }
        return made
      } catch (err: any) {
        setDiskError(err?.message ?? String(err))
        return null
      } finally {
        setCardBusy(false)
        setDiskProgress(null)
      }
    },
    [refreshCard],
  )

  /**
   * Replace the boot splash artwork (a 6400-byte payload from splashArt.ts).
   * The body is the file, so this is HTTP's alone -- USB has no binary POST.
   */
  const setSplashArt = useCallback(async (data: Uint8Array) => {
    if (!api.current?.postRaw) {
      throw new Error('Uploading a splash needs the Wi-Fi link; USB has no binary POST')
    }
    await api.current.postRaw('/api/splash', data)
  }, [])

  /**
   * In pieces over the API, so it's the same on both links.
   *
   * `asDsk` is the tile's "Download as .dsk": a WOZ is a nibble bitstream, so
   * the file is decoded into a 143360-byte DOS-order image first.  The button
   * used to pass the flag and nothing received it, so the user got the .woz the
   * label promised to convert.  Not every WOZ is a standard 16-sector disk;
   * `wozToDsk` throws for those and the error lands in the disk error banner.
   */
  const downloadFromCard = useCallback(
    async (f: CardFile, asDsk = false) => {
      setDiskError(null)
      const CHUNK = 32768
      const parts: Uint8Array[] = []
      const progress = (got: number) =>
        setDiskProgress({
          drive: 7,
          phase: 'downloading',
          percent: Math.min(100, Math.round((got * 100) / (f.size || 1))),
          detail: `Downloading ${f.name}...`,
        })
      try {
        if (api.current?.upload) {
          for (let offset = 0; ; offset += CHUNK) {
            const res = await must('GET', `/api/disks/file?name=${encodeURIComponent(f.name)}&offset=${offset}&len=${CHUNK}`)
            parts.push(res.data)
            progress(offset + res.data.length)
            if (res.data.length < CHUNK || (f.size > 0 && offset + res.data.length >= f.size)) break
          }
        } else {
          parts.push(await getFile(link.current as unknown as SerialLink, `/sdcard/Disks/${f.name}`, progress))
        }
        let bytes = new Blob(parts as BlobPart[])
        let name = f.name
        if (asDsk && /\.woz$/i.test(f.name)) {
          const dsk = wozToDsk(new Uint8Array(await bytes.arrayBuffer()))
          bytes = new Blob([dsk])
          name = f.name.replace(/\.woz$/i, '.dsk')
        }
        const a = document.createElement('a')
        a.href = URL.createObjectURL(bytes)
        a.download = name
        document.body.appendChild(a)
        a.click()
        document.body.removeChild(a)
        URL.revokeObjectURL(a.href)
      } catch (err: any) {
        setDiskError(err?.message ?? String(err))
      } finally {
        setDiskProgress(null)
      }
    },
    [must],
  )

  const bootPreset = useCallback(
    async (preset: string) => {
      setDiskError(null)
      try {
        await mustJob('POST', '/api/disks/boot', { preset })
        await refreshCard()
      } catch (err: any) {
        setDiskError(err?.message ?? String(err))
      }
    },
    [mustJob, refreshCard],
  )

  const clearDiskError = useCallback(() => setDiskError(null), [])

  const clearConsole = useCallback(() => setLines([]), [])
  return useMemo(
    () => ({
      conn,
      targetIp,
      setTargetIp,
      apiBase,
      canSerial,
      baud: BAUD,
      connectSerial,
      connectWithoutVerify,
      connectIp,
      readScreenText,
      call,
      disconnect,
      lines,
      firmwareVersion,
      screen,
      busy,
      diskProgress,
      diskError,
      card,
      cardBusy,
      refreshCard,
      uploadToCard,
      setSplashArt,
      downloadFromCard,
      deleteFromCard,
      mountCard,
      bootPreset,
      clearDiskError,
      pressKey,
      resetKey,
      coldBoot,
      releaseKeys,
      captureScreen,
      setPaddles,
      sendMouse,
      send,
      reconnect,
      clearConsole,
      queryFirmware,
      cardMask,
      printerText,
      printerRaw,
      clearPrinter,
    }),
    [
      conn,
      targetIp,
      setTargetIp,
      apiBase,
      canSerial,
      connectSerial,
      connectWithoutVerify,
      connectIp,
      readScreenText,
      disconnect,
      lines,
      firmwareVersion,
      screen,
      busy,
      diskProgress,
      diskError,
      card,
      cardBusy,
      refreshCard,
      uploadToCard,
      setSplashArt,
      downloadFromCard,
      deleteFromCard,
      mountCard,
      bootPreset,
      clearDiskError,
      pressKey,
      resetKey,
      coldBoot,
      releaseKeys,
      captureScreen,
      setPaddles,
      sendMouse,
      send,
      reconnect,
      clearConsole,
      queryFirmware,
      cardMask,
      printerText,
      printerRaw,
      clearPrinter,
    ],
  )
}
