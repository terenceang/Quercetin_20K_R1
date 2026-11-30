// ============================================================================
//  api.js -- the board's API, over either link.
//
//  httpApi and usbApi have the same call(): the rest of the app can't tell
//  which one it has. The board side is one route table too (a2_api.c).
//
//  USB frames: the request is a console line,
//    api <id> <METHOD> <path>[?query] [body]
//  and the answer comes back as (stream.js collects it),
//    $API <id> <status> <type> <len> <crc32>, $APH <name>: <value>, hex rows, $APE <id>
// ============================================================================

import { encodeCommand } from './protocol.js'

const HTTP_TIMEOUT_MS = 15000
const UPLOAD_TIMEOUT_MS = 120000
/** 40 KB of hex at 115200 is about 4 s; a BMP fallback takes 38 s. */
const USB_TIMEOUT_MS = 60000

const decoder = new TextDecoder()

// ============================================================================
//  API token (board_cfg.c: NVS "board"/"atoken").
//
//  The board requires it on HTTP (the USB console is exempt: it needs the board
//  plugged in).  It is kept in localStorage so a reload does not ask again, and
//  every HTTP call carries it.  The WebSocket handshake cannot set a header, so
//  /api/live takes it in the query string instead.
// ============================================================================

const TOKEN_KEY = 'q2e.apiToken'
let apiToken = ''
try {
  apiToken = (typeof localStorage !== 'undefined' && localStorage.getItem(TOKEN_KEY)) || ''
} catch { /* private mode */ }

/** The token the board gave us, or ''. */
export function getToken() {
  return apiToken
}

/** Remember a token (empty forgets it). Returns it back for convenience. */
export function setToken(token) {
  apiToken = (token || '').toUpperCase().replace(/[^0-9A-Z]/g, '')   // "k7pm-3xq9" is the code too
  try {
    if (typeof localStorage !== 'undefined') {
      if (apiToken) localStorage.setItem(TOKEN_KEY, apiToken)
      else localStorage.removeItem(TOKEN_KEY)
    }
  } catch { /* private mode */ }
  return apiToken
}

// The boot splash's QR opens http://<ip>/#t=<code>: the part after '#' never
// reaches the board.  Keep the code, then drop it from the address bar.
try {
  const m = typeof location !== 'undefined' && location.hash.match(/[#&]t=([^&]+)/)
  if (m) {
    setToken(decodeURIComponent(m[1]))
    history.replaceState(null, '', location.pathname + location.search)
  }
} catch { /* not a browser */ }

// A PC cannot scan the QR: on the first refusal, ask for the code once.
// Cancelled, it does not ask again until the page is reloaded.
let declined = false
function askCode() {
  if (declined || typeof window === 'undefined' || typeof window.prompt !== 'function') return false
  const code = window.prompt("Type the board's code. It is on the boot screen, under the address.")
  if (!code) { declined = true; return false }
  setToken(code)
  return true
}

/**
 * Add the token to a URL (for the WebSocket, which cannot send headers).
 */
export function withToken(url) {
  if (!apiToken) return url
  return `${url}${url.includes('?') ? '&' : '?'}token=${encodeURIComponent(apiToken)}`
}

/** What a 401 means, in the user's words, wherever one surfaces. */
export const TOKEN_HINT =
  "This board needs its code: it is on the boot screen under the address (or Config → Web API Token; the USB console's `auth` prints it)"

function tokenHeaders(base) {
  return apiToken ? { ...base, 'X-A2-Token': apiToken } : base
}

function answer(status, type, headers, data) {
  return {
    status,
    type,
    ok: status >= 200 && status < 300,
    header: (name) => headers[name.toLowerCase()] ?? null,
    data,
    text: () => decoder.decode(data),
    json: () => JSON.parse(decoder.decode(data)),
  }
}

function xhrPostOnce(url, data, { contentType, headers, onProgress, timeoutMs = UPLOAD_TIMEOUT_MS } = {}) {
  return new Promise((resolve, reject) => {
    const xhr = new XMLHttpRequest()
    xhr.open('POST', url)
    xhr.timeout = timeoutMs
    if (contentType) xhr.setRequestHeader('Content-Type', contentType)
    if (apiToken) xhr.setRequestHeader('X-A2-Token', apiToken)
    if (headers) {
      for (const [k, v] of Object.entries(headers)) xhr.setRequestHeader(k, v)
    }
    xhr.upload.onprogress = (e) => onProgress?.(e.loaded)
    xhr.onload = () => {
      if (xhr.status >= 200 && xhr.status < 300) resolve({ ok: true, status: xhr.status })
      else {
        let message = `HTTP ${xhr.status}`
        try { message = JSON.parse(xhr.responseText).message ?? message } catch { /* not JSON */ }
        resolve({ ok: false, status: xhr.status, message })
      }
    }
    xhr.onerror = () => reject(new Error('Upload failed: lost contact with the board'))
    xhr.ontimeout = () => reject(new Error('Upload timed out'))
    xhr.onabort = () => reject(new Error('Upload aborted'))
    xhr.send(data)
  })
}

async function xhrPost(url, data, opts = {}) {
  let res
  for (let tries = 0; tries < 3; tries++) {
    const sent = apiToken
    res = await xhrPostOnce(url, data, opts)
    if (res.ok) return
    // Another request may have got the code while this one waited: just retry.
    if (res.status !== 401 || (apiToken === sent && !askCode())) break
  }
  throw new Error(res.status === 401 ? TOKEN_HINT : res.message)
}

export function httpApi(base) {
  return {
    /** The body is the file, so this one is HTTP's alone; USB has FILE_WRITE. */
    upload(name, data, onProgress) {
      const bytes = data instanceof Uint8Array ? data : new Uint8Array(data)
      const crcHex = (crc32(bytes) >>> 0).toString(16).toUpperCase().padStart(8, '0')
      // Scale timeout for large 32 MB .hdv uploads over Wi-Fi (~85 KB/s; floor 20 KB/s)
      const timeoutMs = Math.max(UPLOAD_TIMEOUT_MS, Math.ceil(bytes.byteLength / 20))
      return xhrPost(`${base}/api/disks/upload?name=${encodeURIComponent(name)}`, bytes, {
        headers: { 'X-File-CRC32': crcHex },
        onProgress,
        timeoutMs,
      })
    },
    /** A raw body (the boot splash artwork), HTTP only. */
    postRaw(path, data, onProgress) {
      return xhrPost(`${base}${path}`, data, { contentType: 'application/octet-stream', onProgress })
    },
    async call(method, path, body, timeoutMs = HTTP_TIMEOUT_MS) {
      const headers = body === undefined ? {} : { 'Content-Type': 'application/json' }
      let res
      for (let tries = 0; tries < 3; tries++) {
        const sent = apiToken
        res = await fetch(base + path, {
          method,
          headers: tokenHeaders(headers),
          body: body === undefined ? undefined : JSON.stringify(body),
          signal: AbortSignal.timeout(timeoutMs),
        })
        // Another request may have got the code while this one waited: just retry.
        if (res.status !== 401 || (apiToken === sent && !askCode())) break
      }
      const out = {}
      res.headers.forEach((v, k) => (out[k] = v))
      return answer(res.status, res.headers.get('Content-Type') ?? '', out, new Uint8Array(await res.arrayBuffer()))
    },
    deliver() {},
    abort() {},
  }
}

const CRC_TABLE = Array.from({ length: 256 }, (_, n) => {
  let c = n
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1
  return c >>> 0
})

export function crc32(bytes) {
  let c = 0xffffffff
  for (const b of bytes) c = CRC_TABLE[(c ^ b) & 0xff] ^ (c >>> 8)
  return (c ^ 0xffffffff) >>> 0
}

export function usbApi(write) {
  const pending = new Map()
  let nextId = 1
  return {
    call(method, path, body, timeoutMs = USB_TIMEOUT_MS) {
      return new Promise((resolve, reject) => {
        const id = nextId++
        const timer = setTimeout(() => {
          pending.delete(id)
          reject(new Error('No answer over USB'))
        }, timeoutMs)
        pending.set(id, { resolve, reject, timer })
        const tail = body === undefined ? '' : ` ${JSON.stringify(body)}`
        write(encodeCommand(`api ${id} ${method} ${path}${tail}`))
      })
    },
    /** A finished frame from stream.js. */
    deliver(e) {
      const p = pending.get(e.id)
      if (!p) return
      pending.delete(e.id)
      clearTimeout(p.timer)
      if (e.data.length !== e.len || crc32(e.data) !== e.crc) p.reject(new Error('Garbled answer over USB'))
      else p.resolve(answer(e.status, e.type, e.headers, e.data))
    },
    /** Reject all in-flight calls immediately when the USB link closes. */
    abort(reason = 'USB link disconnected') {
      for (const p of pending.values()) {
        clearTimeout(p.timer)
        p.reject(new Error(reason))
      }
      pending.clear()
    },
  }
}
