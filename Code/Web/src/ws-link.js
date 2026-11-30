// ============================================================================
//  ws-link.js -- the board's console over Wi-Fi.
//
//  The same bytes as serial-link.js and the same shape, so the rest of the app
//  doesn't care which it holds. The board sends a status line every second:
//  silence means it's gone, and this keeps trying until it's back.
// ============================================================================

const SILENCE_MS = 12000
const RETRY_MS = 2000
/** An empty command line. It keeps the socket off the server's idle list. */
const KEEPALIVE_MS = 1500

export class WsLink {
  constructor(url, name) {
    this.url = url
    this.name = name
    this.onBytes = () => {}
    this.onState = () => {}
    this.state = 'idle'
    this.ws = null
    this.closed = false
    this.timer = null
    this.retry = null
    this._unlisten = null
  }

  setState(state, detail) {
    this.state = state
    this.onState({ kind: 'network', state, detail })
  }

  describe() {
    return `Wi-Fi IP (${this.name})`
  }

  /** Resolves 'ok' or 'error' for the first try; retries carry on regardless. */
  open() {
    return new Promise((resolve) => {
      this.setState('opening', this.name)
      this.connect(resolve)
    })
  }

  connect(done) {
    const ws = new WebSocket(this.url)
    ws.binaryType = 'arraybuffer'
    this.ws = ws
    let heard = Date.now()
    let sent = Date.now()
    let lastTick = Date.now()

    const onVisible = () => {
      if (typeof document !== 'undefined' && !document.hidden && this.ws === ws) {
        heard = Date.now()
        if (ws.readyState === WebSocket.OPEN) {
          ws.send(new Uint8Array([13]))
          sent = heard
        }
      }
    }
    if (typeof document !== 'undefined') document.addEventListener('visibilitychange', onVisible)
    this._unlisten = () => {
      if (typeof document !== 'undefined') document.removeEventListener('visibilitychange', onVisible)
    }

    const lost = () => {
      if (this.ws !== ws) return
      this.ws = null
      clearInterval(this.timer)
      this._unlisten?.()
      this._unlisten = null
      ws.close()
      if (this.closed) return
      // The server can drop an idle socket when it runs short: one quiet try before saying anything.
      if (this.state === 'open' && Date.now() - heard < SILENCE_MS) {
        this.state = 'reopening'
        return this.connect()
      }
      this.setState('error', `Lost contact with ${this.name}`)
      done?.('error')
      this.retry = setTimeout(() => this.connect(), RETRY_MS)
    }

    ws.onopen = () => {
      heard = Date.now()
      this.setState('open', this.name)
      done?.('ok')
    }
    ws.onmessage = (ev) => {
      heard = Date.now()
      this.onBytes(new Uint8Array(ev.data))
    }
    ws.onclose = lost
    ws.onerror = lost
    this.timer = setInterval(() => {
      const now = Date.now()
      if (now - lastTick > 2500) {
        // Browser throttled timers (background tab / sleep): give the link a fresh window.
        heard = now
        sent = 0
      }
      lastTick = now
      if (ws.readyState === WebSocket.OPEN && now - heard > SILENCE_MS) return lost()
      if (ws.readyState === WebSocket.OPEN && now - sent >= KEEPALIVE_MS) {
        ws.send(new Uint8Array([13]))
        sent = now
      }
    }, 500)
  }

  write(bytes) {
    if (this.ws?.readyState === WebSocket.OPEN) this.ws.send(new Uint8Array(bytes))
  }

  async close() {
    this.closed = true
    clearTimeout(this.retry)
    clearInterval(this.timer)
    this._unlisten?.()
    this._unlisten = null
    const ws = this.ws
    this.ws = null
    ws?.close()
    this.state = 'idle'
  }
}
