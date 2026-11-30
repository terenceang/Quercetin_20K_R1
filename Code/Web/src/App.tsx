import { useCallback, useEffect, useRef, useState } from 'react'
import { useApple } from './useApple'
import { PADDLE_CENTER } from './protocol.js'
import { paddleButtonBits } from './keymap.js'
import { PB_MASK, gamepadChanged, readGamepad } from './gamepad.js'
import { Keyboard } from './components/Keyboard'
import { Console } from './components/Console'
import { Screen } from './components/Screen'
import { Gamepad } from './components/Gamepad'
import { FlashBar } from './components/FlashBar'
import { DiskPane } from './components/DiskPane'
import { ModemPane } from './components/ModemPane'
import { PrinterPane } from './components/PrinterPane'
import { ConfigPane } from './components/ConfigPane'
import type { ConfigTab } from './configSections'
import { hasCard } from './cards.js'

declare const __APP_VERSION__: string

import {
  PREF_CONSOLE,
  PREF_SCREEN,
  PREF_PADDLES,
  PREF_DISKS,
  PREF_MODEM,
  PREF_PRINTER,
  getSavedBool,
  setSavedBool,
} from './prefs.js'

export default function App() {
  const apple = useApple()
  const [held, setHeld] = useState({ shift: false, ctrl: false, caps: false, appleO: false, appleC: false })
  const [buttons, setButtons] = useState(0)
  const [paddles, setPaddles] = useState({ x: PADDLE_CENTER, y: PADDLE_CENTER })
  const [detectedGamepad, setDetectedGamepad] = useState<string | null>(null)
  const [gamepadEnabled, setGamepadEnabled] = useState(true)
  const heldRef = useRef(held)
  heldRef.current = held
  const buttonsRef = useRef(buttons)
  buttonsRef.current = buttons
  const lastGpRef = useRef<{ buttons: number; pdl0: number; pdl1: number } | null>(null)

  const store = typeof localStorage !== 'undefined' ? localStorage : null

  // View Visibility Toggles (Screen and Paddles are visible by default; Console hidden)
  const [showScreen, setShowScreenState] = useState(() => getSavedBool(store, PREF_SCREEN, true))
  const [showConsole, setShowConsoleState] = useState(() => getSavedBool(store, PREF_CONSOLE, false))
  const [showPaddles, setShowPaddlesState] = useState(() => getSavedBool(store, PREF_PADDLES, true))
  const [showDisks, setShowDisksState] = useState(() => getSavedBool(store, PREF_DISKS, true))
  const [showModem, setShowModemState] = useState(() => getSavedBool(store, PREF_MODEM, false))
  const [showPrinter, setShowPrinterState] = useState(() => getSavedBool(store, PREF_PRINTER, false))
  // Config is a popup, not a pane: null = closed, otherwise the section it is open at.
  const [configSection, setConfigSection] = useState<ConfigTab | null>(null)
  const [cpuSpeed, setCpuSpeed] = useState(0)

  useEffect(() => {
    if (apple.conn.state !== 'open') {
      setCpuSpeed(0)
      return
    }
    let alive = true
    const poll = () => {
      apple.call('GET', '/api/config', undefined, 2500)
        .then(async (res) => {
          if (!alive || !res.ok) return
          const cfg = await res.json()
          const spd = typeof cfg?.speed_echo === 'number' && cfg?.speed_present ? cfg.speed_echo : cfg?.speed
          if (typeof spd === 'number') setCpuSpeed(spd)
        })
        .catch(() => {})
    }
    poll()
    const id = window.setInterval(poll, 2500)
    return () => { alive = false; window.clearInterval(id) }
  }, [apple.conn.state, apple.call, configSection])

  // One persistence wrapper; the five toggles differ only in key and setter.
  const useToggle = (
    key: string,
    setter: (value: boolean | ((prev: boolean) => boolean)) => void,
  ) =>
    useCallback(
      (show: boolean | ((prev: boolean) => boolean)) => {
        setter((prev) => {
          const next = typeof show === 'function' ? show(prev) : show
          setSavedBool(store, key, next)
          return next
        })
      },
      [store, key, setter],
    )

  const setShowScreen = useToggle(PREF_SCREEN, setShowScreenState)
  const setShowConsole = useToggle(PREF_CONSOLE, setShowConsoleState)
  const setShowPaddles = useToggle(PREF_PADDLES, setShowPaddlesState)
  const setShowDisks = useToggle(PREF_DISKS, setShowDisksState)
  const setShowModem = useToggle(PREF_MODEM, setShowModemState)
  const setShowPrinter = useToggle(PREF_PRINTER, setShowPrinterState)

  // Sync standalone PB0/PB1 (Open/Solid-Apple) changes immediately without
  // disturbing paddle positions or keyboard strobe (mirrors usb_host.c).
  const syncAppleButtons = useCallback(
    (nextAppleO: boolean, nextAppleC: boolean) => {
      const prevBits = paddleButtonBits(heldRef.current)
      const nextBits = paddleButtonBits({ ...heldRef.current, appleO: nextAppleO, appleC: nextAppleC })
      if (nextBits !== prevBits) {
        apple.resetKey(false, nextBits | buttonsRef.current)
      }
    },
    [apple.resetKey],
  )

  const onAppleButton = useCallback(
    (which: 'appleO' | 'appleC', down: boolean) => {
      const s = heldRef.current
      if (s[which] === down) return
      const next = { ...s, [which]: down }
      syncAppleButtons(next.appleO, next.appleC)
      heldRef.current = next
      setHeld(next)
    },
    [syncAppleButtons],
  )

  // Modifier state for the on-screen keyboard and the host's own keys.
  useEffect(() => {
    const h = (e: KeyboardEvent) => {
      const s = heldRef.current
      const nextO =
        e.code === 'AltLeft' || e.code === 'MetaLeft'
          ? true
          : s.appleO && (e.altKey || e.metaKey)
      const nextC =
        e.code === 'AltRight' || e.code === 'MetaRight'
          ? true
          : s.appleC && (e.altKey || e.metaKey)
      const nextShift = e.shiftKey
      const nextCtrl = e.ctrlKey
      const nextCaps = e.code === 'CapsLock' ? !s.caps : s.caps
      if (
        nextShift === s.shift &&
        nextCtrl === s.ctrl &&
        nextCaps === s.caps &&
        nextO === s.appleO &&
        nextC === s.appleC
      ) {
        return
      }
      syncAppleButtons(nextO, nextC)
      const next = {
        ...s,
        shift: nextShift,
        ctrl: nextCtrl,
        caps: nextCaps,
        appleO: nextO,
        appleC: nextC,
      }
      heldRef.current = next
      setHeld(next)
    }
    const up = (e: KeyboardEvent) => {
      const s = heldRef.current
      let next = s
      if (e.code === 'ShiftLeft' || e.code === 'ShiftRight') next = { ...next, shift: false }
      if (e.code === 'ControlLeft' || e.code === 'ControlRight') next = { ...next, ctrl: false }
      if (e.code === 'AltLeft' || e.code === 'MetaLeft') next = { ...next, appleO: false }
      if (e.code === 'AltRight' || e.code === 'MetaRight') next = { ...next, appleC: false }
      if (
        next === s ||
        (next.shift === s.shift &&
          next.ctrl === s.ctrl &&
          next.appleO === s.appleO &&
          next.appleC === s.appleC)
      ) {
        return
      }
      syncAppleButtons(next.appleO, next.appleC)
      heldRef.current = next
      setHeld(next)
    }
    const onBlur = () => {
      const s = heldRef.current
      if (!s.shift && !s.ctrl && !s.appleO && !s.appleC) return
      syncAppleButtons(false, false)
      const next = { ...s, shift: false, ctrl: false, appleO: false, appleC: false }
      heldRef.current = next
      setHeld(next)
    }
    window.addEventListener('keydown', h)
    window.addEventListener('keyup', up)
    window.addEventListener('blur', onBlur)
    return () => {
      window.removeEventListener('keydown', h)
      window.removeEventListener('keyup', up)
      window.removeEventListener('blur', onBlur)
    }
  }, [syncAppleButtons])

  // Event-driven browser Gamepad API polling loop: only runs RAF while a
  // controller is connected (zero idle CPU when no gamepad is attached).
  useEffect(() => {
    let animId = 0
    const stopLoop = () => {
      if (animId) {
        cancelAnimationFrame(animId)
        animId = 0
      }
    }
    const releaseDisconnected = () => {
      if (lastGpRef.current === null) return
      lastGpRef.current = null
      setDetectedGamepad(null)
      setButtons((prev) => prev & ~PB_MASK)
      setPaddles({ x: PADDLE_CENTER, y: PADDLE_CENTER })
      if (gamepadEnabled) {
        apple.setPaddles(paddleButtonBits(heldRef.current), PADDLE_CENTER, PADDLE_CENTER)
      }
    }
    const poll = () => {
      const gp = readGamepad()
      if (gp) {
        setDetectedGamepad((prev) => (prev === gp.id ? prev : gp.id))
        if (gamepadChanged(gp, lastGpRef.current)) {
          lastGpRef.current = { buttons: gp.buttons, pdl0: gp.pdl0, pdl1: gp.pdl1 }
          setButtons((prev) => (prev & ~PB_MASK) | gp.buttons)
          setPaddles({ x: gp.pdl0, y: gp.pdl1 })
          if (gamepadEnabled) {
            const merged = paddleButtonBits(heldRef.current) | gp.buttons
            apple.setPaddles(merged, gp.pdl0, gp.pdl1)
          }
        }
        animId = requestAnimationFrame(poll)
      } else {
        animId = 0
        releaseDisconnected()
      }
    }
    const startIfConnected = () => {
      if (!animId && readGamepad()) animId = requestAnimationFrame(poll)
    }
    const onDisconnected = () => {
      if (!readGamepad()) {
        stopLoop()
        releaseDisconnected()
      }
    }
    startIfConnected()
    window.addEventListener('gamepadconnected', startIfConnected)
    window.addEventListener('gamepaddisconnected', onDisconnected)
    return () => {
      stopLoop()
      window.removeEventListener('gamepadconnected', startIfConnected)
      window.removeEventListener('gamepaddisconnected', onDisconnected)
    }
  }, [apple.setPaddles, gamepadEnabled])

  const press = useCallback(
    (id: string, mods: { shift: boolean; caps: boolean; ctrl: boolean }, btns: number) => {
      // the on-screen CAPS LOCK cap toggles, as the host's Caps Lock key does
      if (id === 'caps') setHeld((s) => ({ ...s, caps: !s.caps }))
      else apple.pressKey(id, mods, btns | buttonsRef.current)
    },
    [apple],
  )

  const onGamepad = useCallback(
    (b: number, x: number, y: number) => {
      setButtons(b)
      setPaddles({ x, y })
      apple.setPaddles(b | paddleButtonBits(heldRef.current), x, y)
    },
    [apple],
  )

  const hasLeftCol = showConsole || showScreen || showDisks
  // The modem is the far end of slot 1's Super Serial Card: no card, no modem.
  const hasModem = hasCard(apple.cardMask, 'ssc')
  const hasPrinter = hasCard(apple.cardMask, 'grappler')
  const hasMouse = hasCard(apple.cardMask, 'mouse')

  return (
    <div className="app">
      <FlashBar
        conn={apple.conn}
        targetIp={apple.targetIp}
        onTargetIpChange={apple.setTargetIp}
        canSerial={apple.canSerial}
        baud={apple.baud}
        progress={apple.diskProgress}
        showScreen={showScreen}
        showConsole={showConsole}
        showPaddles={showPaddles}
        showDisks={showDisks}
        showModem={showModem}
        hasModem={hasModem}
        showPrinter={showPrinter}
        hasPrinter={hasPrinter}
        configOpen={configSection !== null}
        activeConfigSection={configSection}
        onOpenConfig={setConfigSection}
        onColdBoot={apple.coldBoot}
        onToggleScreen={() => setShowScreen((s) => !s)}
        onToggleConsole={() => setShowConsole((s) => !s)}
        onTogglePaddles={() => setShowPaddles((s) => !s)}
        onToggleDisks={() => setShowDisks((s) => !s)}
        onToggleModem={() => setShowModem((s) => !s)}
        onTogglePrinter={() => setShowPrinter((s) => !s)}
        onSerial={apple.connectSerial}
        onSerialNoVerify={apple.connectWithoutVerify}
        onConnectIp={apple.connectIp}
        onDisconnect={apple.disconnect}
        onReconnect={apple.reconnect}
      />

      <main className={!hasLeftCol ? 'no-left-col' : ''}>
        {hasLeftCol && (
          <div className="col-left">
            {showDisks && (
              <DiskPane
                progress={apple.diskProgress}
                error={apple.diskError}
                card={apple.card}
                cardBusy={apple.cardBusy}
                onCardRefresh={apple.refreshCard}
                onCardUpload={apple.uploadToCard}
                onCardDownload={apple.downloadFromCard}
                onCardDelete={apple.deleteFromCard}
                onCardMount={apple.mountCard}
                onBootPreset={apple.bootPreset}
                onClearError={apple.clearDiskError}
                onClose={() => setShowDisks(false)}
                disabled={apple.conn.state !== 'open'}
                cardMask={apple.cardMask}
              />
            )}
            {showConsole && (
              <Console
                lines={apple.lines}
                onClear={apple.clearConsole}
                onClose={() => setShowConsole(false)}
              />
            )}
            {showScreen && (
              <Screen
                screen={apple.screen}
                onCapture={apple.captureScreen}
                readText={apple.readScreenText}
                busy={apple.busy}
                hasMouse={hasMouse}
                onMouse={apple.sendMouse}
                onClose={() => setShowScreen(false)}
              />
            )}
          </div>
        )}

        <div className="col-right">
          {showPrinter && hasPrinter && (
            <PrinterPane
              text={apple.printerText}
              raw={apple.printerRaw}
              onClear={apple.clearPrinter}
              onClose={() => setShowPrinter(false)}
            />
          )}
          {showModem && hasModem && (
            <ModemPane
              call={apple.call}
              connected={apple.conn.state === 'open'}
              paused={apple.diskProgress !== null}
              onClose={() => setShowModem(false)}
            />
          )}
          {showPaddles && (
            <Gamepad
              buttons={buttons}
              x={paddles.x}
              y={paddles.y}
              detectedGamepad={detectedGamepad}
              onChange={onGamepad}
              call={apple.call}
              connected={apple.conn.state === 'open'}
              onClose={() => setShowPaddles(false)}
            />
          )}
          <Keyboard
            onPress={press}
            onReset={apple.resetKey}
            onRelease={apple.releaseKeys}
            onAppleButton={onAppleButton}
            held={held}
            conn={apple.conn}
            canSerial={apple.canSerial}
            onConnect={apple.connectSerial}
            cpuSpeed={cpuSpeed}
          />
        </div>
      </main>

      {/* Config popup: opened from the ⚙ Config dropdown, at the picked section. */}
      {configSection && (
        <ConfigPane
          initialTab={configSection}
          call={apple.call}
          apiBase={apple.apiBase}
          connected={apple.conn.state === 'open'}
          overWifi={apple.conn.transport === 'network'}
          serialConnected={apple.conn.state === 'open' && apple.conn.transport === 'serial'}
          onDisconnect={apple.disconnect}
          connState={apple.conn.state}
          onClose={() => setConfigSection(null)}
          onWarmReset={() => {
            const btns = paddleButtonBits(heldRef.current) | buttonsRef.current
            apple.resetKey(true, btns)
            setTimeout(() => apple.resetKey(false, paddleButtonBits(heldRef.current) | buttonsRef.current), 100)
          }}
          onColdBoot={apple.coldBoot}
          onBootPreset={apple.bootPreset}
          onSplashUpload={apple.setSplashArt}
          gamepadName={detectedGamepad}
          gamepadPdl0={paddles.x}
          gamepadPdl1={paddles.y}
          gamepadButtons={buttons}
          gamepadEnabled={gamepadEnabled}
          onGamepadEnabledChange={setGamepadEnabled}
        />
      )}

      <footer className="app-footer">
        <div className="footer-item">
          <span className="footer-label">Web Companion:</span>
          <strong className="footer-val">{__APP_VERSION__}</strong>
        </div>
        <div className="footer-item">
          <span
            className={`footer-status-dot ${apple.conn.state === 'open' ? 'connected' : ''}`}
            title={apple.conn.state === 'open' ? 'Connected' : 'Disconnected'}
          />
          <span className="footer-label">Firmware:</span>
          <strong
            className={`footer-val ${apple.conn.state === 'open' ? 'clickable' : ''}`}
            onClick={apple.conn.state === 'open' ? () => apple.queryFirmware() : undefined}
            title={apple.conn.state === 'open' ? 'Click to re-query firmware version from board' : undefined}
          >
            {apple.conn.state === 'open'
              ? (apple.firmwareVersion ?? 'Detecting...')
              : 'Not connected'}
          </strong>
          {apple.conn.state === 'open' && (
            <button
              type="button"
              className="shelf-btn-icon"
              style={{ fontSize: '0.75rem', padding: '1px 4px', marginLeft: '4px', verticalAlign: 'middle' }}
              onClick={() => apple.queryFirmware()}
              title="Re-query firmware version from board"
              aria-label="Refresh firmware version"
            >
              ↻
            </button>
          )}
        </div>
      </footer>
    </div>
  )
}
