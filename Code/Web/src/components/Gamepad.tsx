import { useEffect, useRef, useState, useCallback } from 'react'
import { PADDLE_BUTTONS } from '../keymap.js'
import { PADDLE_CENTER } from '../protocol.js'
import { AppleGlyph } from './AppleGlyph.js'
import { IconGamepad, IconTarget } from './Icons'

interface Props {
  buttons: number
  x: number
  y: number
  detectedGamepad?: string | null
  onChange: (buttons: number, x: number, y: number) => void
  call?: (method: string, path: string, body?: unknown) => Promise<Response>
  connected?: boolean
  onClose?: () => void
}

interface UsbHostGamepad {
  gamepads: number
  pdl0: number
  pdl1: number
  buttons: number
}

/**
 * The two game buttons and the two paddles.
 *
 * There are two, not three: the //e's keyboard has an Open-Apple and a
 * Solid-Apple key and they are wired to hand-control buttons 0 and 1, which is
 * the whole of the game input on the machine. The RTL does decode a third
 * pushbutton at $C063, but no //e key can close it, so there is nothing to put
 * here.
 *
 * Positions are only sent when something moves, because the firmware latches
 * them rather than counting.
 */
export function Gamepad({ buttons, x, y, detectedGamepad = null, onChange, call, connected, onClose }: Props) {
  const set = (b: number, px = x, py = y) => onChange(b, px, py)

  const [controlMode, setControlMode] = useState<'both' | 'sliders' | 'stick'>('both')
  const [springCenter, setSpringCenter] = useState(true)
  const [usbHost, setUsbHost] = useState<UsbHostGamepad | null>(null)

  const stickRef = useRef<HTMLDivElement>(null)
  const isDragging = useRef(false)
  // On-screen paddle buttons currently pressed by a pointer, so hover-leave doesn't send spurious releases
  const pressedBtns = useRef(new Set<number>())
  const dragPending = useRef<{ b: number; x: number; y: number; raf: number }>({
    b: buttons,
    x,
    y,
    raf: 0,
  })
  const lastSent = useRef<{ b: number; x: number; y: number }>({ b: buttons, x, y })
  const onChangeRef = useRef(onChange)
  onChangeRef.current = onChange

  const emitNow = useCallback((b: number, px: number, py: number) => {
    const p = dragPending.current
    if (p.raf) {
      cancelAnimationFrame(p.raf)
      p.raf = 0
    }
    if (lastSent.current.b === b && lastSent.current.x === px && lastSent.current.y === py) return
    lastSent.current = { b, x: px, y: py }
    onChangeRef.current(b, px, py)
  }, [])

  const emitThrottled = useCallback((b: number, px: number, py: number) => {
    const p = dragPending.current
    p.b = b
    p.x = px
    p.y = py
    if (p.raf) return
    p.raf = requestAnimationFrame(() => {
      p.raf = 0
      if (lastSent.current.b === p.b && lastSent.current.x === p.x && lastSent.current.y === p.y) return
      lastSent.current = { b: p.b, x: p.x, y: p.y }
      onChangeRef.current(p.b, p.x, p.y)
    })
  }, [])

  useEffect(() => {
    return () => {
      if (dragPending.current.raf) cancelAnimationFrame(dragPending.current.raf)
    }
  }, [])

  // Reset paddles to center
  const onCenter = useCallback(() => {
    emitNow(buttons, PADDLE_CENTER, PADDLE_CENTER)
  }, [buttons, emitNow])

  // 2D Joystick Touch / Mouse interaction (coalesced per animation frame while dragging)
  const handleStickPointer = useCallback(
    (e: React.PointerEvent<HTMLDivElement>, immediate: boolean) => {
      const el = stickRef.current
      if (!el) return
      const rect = el.getBoundingClientRect()
      const clientX = Math.max(rect.left, Math.min(rect.right, e.clientX))
      const clientY = Math.max(rect.top, Math.min(rect.bottom, e.clientY))
      const normX = (clientX - rect.left) / rect.width
      const normY = (clientY - rect.top) / rect.height
      const newX = Math.round(normX * 255)
      const newY = Math.round(normY * 255)
      if (immediate) emitNow(buttons, newX, newY)
      else emitThrottled(buttons, newX, newY)
    },
    [buttons, emitNow, emitThrottled],
  )

  const onStickPointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    isDragging.current = true
    e.currentTarget.setPointerCapture(e.pointerId)
    handleStickPointer(e, true)
  }

  const onStickPointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    if (isDragging.current) {
      handleStickPointer(e, false)
    }
  }

  const onStickPointerUp = () => {
    if (isDragging.current) {
      isDragging.current = false
      if (springCenter) {
        emitNow(buttons, PADDLE_CENTER, PADDLE_CENTER)
      } else if (dragPending.current.raf) {
        const p = dragPending.current
        emitNow(p.b, p.x, p.y)
      }
    }
  }

  // Poll Copper's USB Host port (/api/host) so a gamepad plugged into Port 2
  // (J11) shows its badge and live stick/button state here too.
  useEffect(() => {
    if (!connected || !call) {
      setUsbHost(null)
      return
    }
    let alive = true
    let timer = 0
    const pollHost = async () => {
      let delay = 1500
      try {
        const res = await call('GET', '/api/host')
        if (!alive || !res.ok) return
        const d = await res.json()
        if (!alive) return
        const gamepads = Number(d.gamepads ?? 0)
        if (gamepads > 0) delay = 400
        setUsbHost({
          gamepads,
          pdl0: Number(d.pdl0 ?? PADDLE_CENTER),
          pdl1: Number(d.pdl1 ?? PADDLE_CENTER),
          buttons: Number(d.buttons ?? 0),
        })
      } catch {
        /* ignore transient poll error */
      } finally {
        if (alive) timer = window.setTimeout(() => void pollHost(), delay)
      }
    }
    void pollHost()
    return () => {
      alive = false
      window.clearTimeout(timer)
    }
  }, [connected, call])

  const useUsbMirror = Boolean(usbHost && usbHost.gamepads > 0 && !detectedGamepad && !isDragging.current)
  const dispX = useUsbMirror ? usbHost!.pdl0 : x
  const dispY = useUsbMirror ? usbHost!.pdl1 : y
  const dispButtons = useUsbMirror ? (buttons | usbHost!.buttons) : buttons

  return (
    <section className="pane gamepad-pane">
      <header>
        <div className="pane-title-group">
          <h2>Paddles</h2>
          <span className="hint">$C061, $C062, $C064, $C065</span>
        </div>
        <div className="pane-header-actions">
          <button
            type="button"
            className="opt-pill"
            onClick={onCenter}
            title={`Reset both paddles to center (${PADDLE_CENTER}, ${PADDLE_CENTER})`}
          >
            <IconTarget size={12} /> Center
          </button>
          {onClose && (
            <button
              type="button"
              className="pane-close-btn"
              onClick={onClose}
              title="Hide paddles pane"
              aria-label="Close paddles"
            >
              &times;
            </button>
          )}
        </div>
      </header>

      {/* Options Strip */}
      <div className="options-strip gamepad-options">
        <div className="option-group">
          <span className="opt-label">View:</span>
          {(['both', 'sliders', 'stick'] as const).map((m) => (
            <button
              key={m}
              type="button"
              className={'opt-pill' + (controlMode === m ? ' selected' : '')}
              onClick={() => setControlMode(m)}
            >
              {m === 'both' ? 'Both' : m === 'sliders' ? 'Sliders' : '2D Stick'}
            </button>
          ))}
        </div>

        {controlMode !== 'sliders' && (
          <div className="option-group">
            <label className="opt-checkbox-label">
              <input
                type="checkbox"
                checked={springCenter}
                onChange={(e) => setSpringCenter(e.target.checked)}
              />
              Spring Return
            </label>
          </div>
        )}

        {detectedGamepad && (
          <div className="option-group">
            <span className="gamepad-badge" title="Physical controller mapped to Apple //e paddles">
              <IconGamepad size={12} /> {detectedGamepad}
            </span>
          </div>
        )}

        {usbHost && usbHost.gamepads > 0 && (
          <div className="option-group">
            <span className="gamepad-badge" title="USB Host controller connected to Port 2 (J11)">
              <IconGamepad size={12} /> USB Host{usbHost.gamepads > 1 ? ` (×${usbHost.gamepads})` : ''}
            </span>
          </div>
        )}
      </div>

      {/* Hand-Control Pushbuttons */}
      <div className="gamepad-buttons">
        {PADDLE_BUTTONS.map((b) => (
          <button
            key={b.key}
            className={'paddle-btn' + (dispButtons & b.bit ? ' on' : '')}
            onPointerDown={() => {
              pressedBtns.current.add(b.bit)
              set(buttons | b.bit)
            }}
            onPointerUp={() => {
              if (pressedBtns.current.delete(b.bit)) set(buttons & ~b.bit)
            }}
            onPointerLeave={() => {
              if (pressedBtns.current.delete(b.bit)) set(buttons & ~b.bit)
            }}
            onPointerCancel={() => {
              if (pressedBtns.current.delete(b.bit)) set(buttons & ~b.bit)
            }}
            title={`Hand-control button ${b.which}`}
          >
            <AppleGlyph solid={b.key === 'apple-c'} /> {b.label}
          </button>
        ))}
      </div>

      {/* Interactive 2D Virtual Joystick */}
      {(controlMode === 'stick' || controlMode === 'both') && (
        <div className="joystick-wrapper">
          <div
            ref={stickRef}
            className="joystick-pad"
            onPointerDown={onStickPointerDown}
            onPointerMove={onStickPointerMove}
            onPointerUp={onStickPointerUp}
            onPointerCancel={onStickPointerUp}
            title="Drag to steer both Paddle 0 (X) and Paddle 1 (Y) at once"
          >
            <div className="joystick-crosshair-h" />
            <div className="joystick-crosshair-v" />
            <div
              className="joystick-thumb"
              style={{
                left: `${(dispX / 255) * 100}%`,
                top: `${(dispY / 255) * 100}%`,
              }}
            />
          </div>
          <div className="joystick-readout">
            <span>Pdl 0 (X): <strong>{dispX}</strong></span>
            <span>Pdl 1 (Y): <strong>{dispY}</strong></span>
          </div>
        </div>
      )}

      {/* Individual Sliders */}
      {(controlMode === 'sliders' || controlMode === 'both') && (
        <div className="paddles-sliders">
          <label className="paddle">
            <span>Paddle 0 (X)</span>
            <input
              type="range"
              min={0}
              max={255}
              value={dispX}
              onChange={(e) => emitThrottled(buttons, Number(e.target.value), y)}
            />
            <output>{dispX}</output>
          </label>
          <label className="paddle">
            <span>Paddle 1 (Y)</span>
            <input
              type="range"
              min={0}
              max={255}
              value={dispY}
              onChange={(e) => emitThrottled(buttons, x, Number(e.target.value))}
            />
            <output>{dispY}</output>
          </label>
        </div>
      )}

      <p className="dim small">
        The FPGA starts a countdown (<code>x &times; 11</code>&nbsp;cycles, up to 2.74&nbsp;ms) when
        the ROM reads $C070, and $C064 or $C065 reads back 1 until it runs out. Centre is 128, as the
        hardware sits.
      </p>
    </section>
  )
}
