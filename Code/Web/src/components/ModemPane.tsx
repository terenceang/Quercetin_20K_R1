import { useEffect, useRef, useState } from 'react'

type Call = (method: string, path: string, body?: unknown, timeoutMs?: number) => Promise<any>

/** GET /api/ssc (a2_api.c api_ssc, ssc_modem.c ssc_modem_status_json). */
interface Ssc {
  card: { present: boolean }
  online: boolean
  connected: boolean
  peer: string
  baud: number
  dtr: boolean
  dcd: boolean
}

interface Props {
  call: Call
  connected: boolean
  /** A USB file transfer owns the link: do not poll over it. */
  paused?: boolean
  onClose?: () => void
}

const POLL_MS = 2000

function describe(s: Ssc | null, connected: boolean) {
  if (!connected) return 'not connected to the board'
  if (!s) return 'reading…'
  if (!s.card.present) return 'no Super Serial Card in this FPGA image'
  if (s.connected) return `connected to ${s.peer} at ${s.baud} baud${s.online ? '' : ' (command mode)'}`
  return `on hook · ${s.baud} baud · DTR ${s.dtr ? 'on' : 'off'}`
}

/**
 * The Hayes modem behind the Super Serial Card.  The modem is the board's own
 * (Firmware/src/ssc_modem.c): it runs the AT interpreter and dials telnet hosts
 * over the ESP32's Wi-Fi, so this pane only watches it (GET /api/ssc) and types
 * at it (POST /api/ssc).  The Apple's comm program can do the same with AT
 * commands; the modem's answers appear on the //e, not here.
 */
export function ModemPane({ call, connected, paused = false, onClose }: Props) {
  const [ssc, setSsc] = useState<Ssc | null>(null)
  const [log, setLog] = useState<string[]>([])
  const [dial, setDial] = useState('')
  const [at, setAt] = useState('')
  const box = useRef<HTMLPreElement>(null)
  const status = describe(ssc, connected)

  useEffect(() => {
    if (!connected || paused) return
    let live = true
    const read = async () => {
      try {
        const res = await call('GET', '/api/ssc')
        if (live && res.ok) setSsc(res.json())
      } catch { /* the board went away: the last reading stays up */ }
    }
    void read()
    const timer = setInterval(read, POLL_MS)
    return () => {
      live = false
      clearInterval(timer)
    }
  }, [call, connected, paused])

  // The status line is the modem's only voice here: keep its changes.
  useEffect(() => {
    setLog((l) => [...l, `[${new Date().toLocaleTimeString()}] ${status}`].slice(-50))
  }, [status])
  useEffect(() => {
    if (box.current) box.current.scrollTop = box.current.scrollHeight
  }, [log])

  const post = async (body: Record<string, unknown>, said: string) => {
    let line = said
    try {
      const res = await call('POST', '/api/ssc', body)
      if (!res.ok) {
        let why = `HTTP ${res.status}`
        try { why = res.json().message ?? why } catch { /* not JSON */ }
        line = `${said}: ${why}`
      }
    } catch (e: any) {
      line = `${said}: ${e?.message ?? e}`
    }
    setLog((l) => [...l, line].slice(-50))
  }

  const onDial = (e: React.FormEvent) => {
    e.preventDefault()
    const target = dial.trim()
    if (!target) return
    const colon = target.lastIndexOf(':')
    const host = colon > 0 ? target.slice(0, colon) : target
    const port = colon > 0 ? Number(target.slice(colon + 1)) || 23 : 23
    void post({ action: 'dial', host, port }, `ATDT ${host}:${port}`)
  }

  const onAt = (e: React.FormEvent) => {
    e.preventDefault()
    const command = at.trim()
    if (!command) return
    setAt('')
    void post({ action: 'at', command }, command)
  }

  const usable = connected && Boolean(ssc?.card.present)

  return (
    <section className="pane console-pane modem-pane">
      <header>
        <div className="pane-title-group">
          <h2>Modem</h2>
          <span className="hint">Super Serial Card</span>
        </div>
        <div className="pane-header-actions">
          <button
            type="button"
            onClick={() => void post({ action: 'hangup' }, 'ATH')}
            disabled={!usable || !ssc?.connected}
            title="Hang up (as ATH)"
          >
            Hang up
          </button>
          {onClose && (
            <button
              type="button"
              className="pane-close-btn"
              onClick={onClose}
              aria-label="Close modem"
              title="Close modem"
            >
              &times;
            </button>
          )}
        </div>
      </header>
      <div className="modem-status">{status}</div>
      <form className="modem-gateway" onSubmit={onDial}>
        <label htmlFor="modem-dial">Dial a telnet host</label>
        <input
          id="modem-dial"
          type="text"
          value={dial}
          placeholder="bbs.example.net:23"
          onChange={(e) => setDial(e.target.value)}
          disabled={!usable}
          spellCheck={false}
        />
      </form>
      <form className="modem-gateway" onSubmit={onAt}>
        <label htmlFor="modem-at">AT command</label>
        <input
          id="modem-at"
          type="text"
          value={at}
          placeholder="ATZ"
          onChange={(e) => setAt(e.target.value)}
          disabled={!usable}
          spellCheck={false}
        />
      </form>
      <pre ref={box} className="console modem-log">
        {log.join('\n')}
      </pre>
    </section>
  )
}
