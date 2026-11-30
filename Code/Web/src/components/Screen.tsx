import { useEffect, useMemo, useRef, useState, useCallback } from 'react'
import {
  PREF_SCREEN_SCANLINES,
  PREF_SCREEN_AUTOREFRESH,
  getSavedString,
  setSavedString,
  getSavedBool,
  setSavedBool,
} from '../prefs.js'
import { PKT_MOUSE_BTN_MASK, PKT_MOUSE_DELTA_MAX } from '../protocol.js'
import type { Screen as ScreenFrame } from '../useApple'
import { IconCamera, IconClipboard, IconGear, IconImage } from './Icons'

interface Props {
  screen: ScreenFrame | null
  onCapture: () => void
  readText: () => Promise<string>
  busy: boolean
  hasMouse?: boolean
  onMouse?: (buttons: number, dx: number, dy: number) => void
  onClose?: () => void
}

/** Shows what the board's capture engine (a2_screencap.c) rendered and encoded: no drawing here. */
export function Screen({ screen, onCapture, readText, busy, hasMouse = false, onMouse, onClose }: Props) {
  const store = typeof localStorage !== 'undefined' ? localStorage : null
  const containerRef = useRef<HTMLDivElement>(null)
  const [mouseLocked, setMouseLocked] = useState(false)
  const mouseAccum = useRef({ dx: 0, dy: 0, btn: 0, raf: 0 })

  const [scanlines, setScanlinesState] = useState(() =>
    getSavedBool(store, PREF_SCREEN_SCANLINES, false),
  )
  const [autoRefresh, setAutoRefreshState] = useState<number>(() => {
    const v = Number(getSavedString(store, PREF_SCREEN_AUTOREFRESH, '0'))
    return isNaN(v) ? 0 : v
  })
  const [showOptions, setShowOptions] = useState(false)
  const [copiedText, setCopiedText] = useState(false)
  const [copiedImage, setCopiedImage] = useState(false)

  const setScanlines = useCallback(
    (s: boolean) => {
      setScanlinesState(s)
      setSavedBool(store, PREF_SCREEN_SCANLINES, s)
    },
    [store],
  )

  const setAutoRefresh = useCallback(
    (sec: number) => {
      setAutoRefreshState(sec)
      setSavedString(store, PREF_SCREEN_AUTOREFRESH, String(sec))
    },
    [store],
  )

  useEffect(() => {
    if (autoRefresh <= 0) return
    const interval = setInterval(() => {
      if (!busy) onCapture()
    }, autoRefresh * 1000)
    return () => clearInterval(interval)
  }, [autoRefresh, busy, onCapture])

  const blob = useMemo(
    () => (screen ? new Blob([screen.image as BlobPart], { type: screen.mime }) : null),
    [screen],
  )
  const [url, setUrl] = useState<string | null>(null)
  useEffect(() => {
    if (!blob) return
    const u = URL.createObjectURL(blob)
    setUrl(u)
    return () => URL.revokeObjectURL(u)
  }, [blob])

  const onSave = useCallback(() => {
    if (!url || !screen) return
    const a = document.createElement('a')
    a.download = `apple2e-screen-${Date.now()}.${screen.mime === 'image/png' ? 'png' : 'bmp'}`
    a.href = url
    a.click()
  }, [url, screen])

  const onCopyImage = useCallback(() => {
    if (!blob || typeof ClipboardItem === 'undefined') return
    navigator.clipboard
      ?.write([new ClipboardItem({ [blob.type]: blob })])
      .then(() => {
        setCopiedImage(true)
        setTimeout(() => setCopiedImage(false), 2000)
      })
      .catch((err) => console.error('Failed to copy image to clipboard:', err))
  }, [blob])

  const onCopyText = useCallback(() => {
    readText()
      .then((text) => navigator.clipboard?.writeText(text))
      .then(() => {
        setCopiedText(true)
        setTimeout(() => setCopiedText(false), 2000)
      })
      .catch(() => {})
  }, [readText])

  useEffect(() => {
    if (!hasMouse || !onMouse) return
    const flush = () => {
      const m = mouseAccum.current
      m.raf = 0
      const dx = Math.max(-PKT_MOUSE_DELTA_MAX, Math.min(PKT_MOUSE_DELTA_MAX, Math.round(m.dx)))
      const dy = Math.max(-PKT_MOUSE_DELTA_MAX, Math.min(PKT_MOUSE_DELTA_MAX, Math.round(m.dy)))
      m.dx -= dx
      m.dy -= dy
      if (dx !== 0 || dy !== 0) onMouse(m.btn, dx, dy)
      if (m.dx !== 0 || m.dy !== 0) m.raf = requestAnimationFrame(flush)
    }
    const onLockChange = () => {
      const locked = document.pointerLockElement === containerRef.current
      setMouseLocked(locked)
      if (!locked && mouseAccum.current.btn !== 0) {
        mouseAccum.current.btn = 0
        onMouse(0, 0, 0)
      }
    }
    const onMove = (e: MouseEvent) => {
      if (document.pointerLockElement !== containerRef.current) return
      const m = mouseAccum.current
      m.dx += e.movementX
      m.dy += e.movementY
      if (!m.raf) m.raf = requestAnimationFrame(flush)
    }
    const onBtn = (e: MouseEvent) => {
      if (document.pointerLockElement !== containerRef.current) return
      const btn = e.buttons & PKT_MOUSE_BTN_MASK
      const m = mouseAccum.current
      if (btn !== m.btn) {
        m.btn = btn
        const dx = Math.max(-PKT_MOUSE_DELTA_MAX, Math.min(PKT_MOUSE_DELTA_MAX, Math.round(m.dx)))
        const dy = Math.max(-PKT_MOUSE_DELTA_MAX, Math.min(PKT_MOUSE_DELTA_MAX, Math.round(m.dy)))
        m.dx -= dx
        m.dy -= dy
        onMouse(btn, dx, dy)
      }
    }
    document.addEventListener('pointerlockchange', onLockChange)
    window.addEventListener('mousemove', onMove)
    window.addEventListener('mousedown', onBtn)
    window.addEventListener('mouseup', onBtn)
    return () => {
      document.removeEventListener('pointerlockchange', onLockChange)
      window.removeEventListener('mousemove', onMove)
      window.removeEventListener('mousedown', onBtn)
      window.removeEventListener('mouseup', onBtn)
      if (mouseAccum.current.raf) {
        cancelAnimationFrame(mouseAccum.current.raf)
        mouseAccum.current.raf = 0
      }
      if (mouseAccum.current.btn !== 0) {
        mouseAccum.current.btn = 0
        onMouse(0, 0, 0)
      }
    }
  }, [hasMouse, onMouse])

  const toggleMouseLock = useCallback(() => {
    if (!hasMouse || !containerRef.current) return
    if (document.pointerLockElement === containerRef.current) {
      document.exitPointerLock?.()
    } else {
      containerRef.current.requestPointerLock?.()
    }
  }, [hasMouse])

  return (
    <section className="pane screen-pane">
      <header>
        <div className="pane-title-group">
          <h2>Screen</h2>
          <span className="hint">Live Framebuffer Capture</span>
        </div>
        <div className="pane-header-actions">
          {hasMouse && onMouse && (
            <button
              type="button"
              className={'btn-options-toggle' + (mouseLocked ? ' active' : '')}
              onClick={toggleMouseLock}
              title="Capture pointer for the Apple II Mouse Card (Esc to release)"
              aria-pressed={mouseLocked}
            >
              {mouseLocked ? 'Mouse: Captured (Esc)' : 'Mouse'}
            </button>
          )}
          <button
            type="button"
            className="btn-capture"
            onClick={onCapture}
            disabled={busy}
            title="Read the screen from video RAM while the //e keeps running"
          >
            {busy ? 'Capturing...' : 'Capture'}
          </button>
          {screen && (
            <>
              <button type="button" className="btn-screen-action" onClick={onSave} title="Save this capture">
                <IconCamera /> {screen.mime === 'image/png' ? 'PNG' : 'BMP'}
              </button>
              {screen.mime === 'image/png' && (
                <button
                  type="button"
                  className="btn-screen-action"
                  onClick={onCopyImage}
                  title="Copy this capture to the clipboard"
                >
                  {copiedImage ? '✓ Copied' : <><IconImage /> Copy Image</>}
                </button>
              )}
              {(
                <button
                  type="button"
                  className="btn-screen-action"
                  onClick={onCopyText}
                  title="Copy the text page to the clipboard"
                >
                  {copiedText ? '✓ Copied' : <><IconClipboard /> Copy Text</>}
                </button>
              )}
            </>
          )}
          <button
            type="button"
            className={'btn-options-toggle' + (showOptions ? ' active' : '')}
            onClick={() => setShowOptions((o) => !o)}
            title="Browser display options (scanline overlay, auto-refresh)"
            aria-pressed={showOptions}
          >
            <IconGear /> Options
          </button>
          {onClose && (
            <button
              type="button"
              className="pane-close-btn"
              onClick={onClose}
              title="Hide screen pane"
              aria-label="Close screen"
            >
              &times;
            </button>
          )}
        </div>
      </header>

      {showOptions && (
        <div className="options-strip screen-options" role="region" aria-label="Screen Options">
          <div className="option-group">
            <label className="opt-checkbox-label">
              <input
                type="checkbox"
                checked={scanlines}
                onChange={(e) => setScanlines(e.target.checked)}
              />
              Scanlines (this view only)
            </label>
          </div>

          <div className="option-group">
            <span className="opt-label">Auto-Poll:</span>
            {[
              { sec: 0, label: 'Off' },
              { sec: 2, label: '2s' },
              { sec: 5, label: '5s' },
            ].map((opt) => (
              <button
                key={opt.sec}
                type="button"
                className={'opt-pill' + (autoRefresh === opt.sec ? ' selected' : '')}
                onClick={() => setAutoRefresh(opt.sec)}
              >
                {opt.label}
              </button>
            ))}
          </div>
        </div>
      )}

      <div
        ref={containerRef}
        className={'screen-container' + (scanlines ? ' with-scanlines' : '')}
        onClick={hasMouse && onMouse && !mouseLocked && url ? toggleMouseLock : undefined}
      >
        {url ? (
          <img className="screen" src={url} alt="Apple //e screen capture" width={560} height={384} />
        ) : (
          <div className="screen-empty">
            <button
              type="button"
              className="btn-capture-hero"
              onClick={onCapture}
              disabled={busy}
            >
              {busy ? 'Capturing...' : <><IconCamera /> Capture Screen</>}
            </button>
            <p className="screen-empty-hint">
              Reads video RAM over SPI while the //e runs. Enable Auto-Poll in ⚙ Options for continuous updates.
            </p>
          </div>
        )}
      </div>

      {screen ? (
        <p className="screen-status">
          {screen.text
            ? screen.col80
              ? '80-COL TEXT'
              : 'TEXT'
            : screen.dhires
              ? 'DOUBLE HIRES'
              : screen.hires
                ? 'HIRES'
                : 'LORES'}
          {screen.mixed ? ' + MIXED' : ''} &middot; {screen.page2 ? 'PAGE 2' : 'PAGE 1'} &middot;{' '}
          PLL {screen.pll ? 'locked' : 'unlocked'}
          {screen.partial ? ' \u00b7 main half only (aux RAM unreadable)' : ''}
        </p>
      ) : (
        <p className="dim">
          Not captured yet. This reads video RAM over the board's SPI link while the //e keeps
          running, so a fast-moving screen can tear.
        </p>
      )}
    </section>
  )
}
