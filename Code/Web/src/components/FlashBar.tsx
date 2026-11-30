import { useEffect, useRef, useState } from 'react'
import type { Conn, DiskProgress } from '../useApple'
import { formatConnState } from '../prefs.js'
import { CONFIG_GROUPS, CONFIG_SECTIONS } from '../configSections'
import type { ConfigTab } from '../configSections'
import { ConfigSectionIcon, IconBolt, IconGear, IconGlobe, IconPower } from './Icons'

interface Props {
  conn: Conn
  targetIp: string
  onTargetIpChange: (ip: string) => void
  canSerial: boolean
  baud: number
  progress?: DiskProgress | null
  showScreen: boolean
  showConsole: boolean
  showPaddles: boolean
  showDisks: boolean
  showModem: boolean
  /** False when the FPGA image has no Super Serial Card: the modem toggle is hidden. */
  hasModem?: boolean
  showPrinter?: boolean
  /** False when the profile has no parallel printer card: the printer toggle is hidden. */
  hasPrinter?: boolean
  /** The config popup is open (any section). */
  configOpen?: boolean
  /** Currently open config section (for highlighting in the dropdown). */
  activeConfigSection?: ConfigTab | null
  /** The Config dropdown picked a section: open the popup there. */
  onOpenConfig?: (tab: ConfigTab) => void
  /** Cold Boot: hardware reload and autoboot. The menu asks before calling this. */
  onColdBoot?: () => void
  onToggleScreen: () => void
  onToggleConsole: () => void
  onTogglePaddles: () => void
  onToggleDisks: () => void
  onToggleModem: () => void
  onTogglePrinter?: () => void
  onSerial: () => void
  onSerialNoVerify?: () => void
  onConnectIp?: (ip: string) => Promise<string>
  onDisconnect: () => void
  onReconnect: () => void
}

/**
 * How the app reaches the machine and controls view visibility.
 * Supports direct USB Web Serial (115200) and Wi-Fi / IP Address (ESP32 REST).
 */
export function FlashBar({
  conn,
  targetIp,
  onTargetIpChange,
  canSerial,
  baud,
  progress,
  showScreen,
  showConsole,
  showPaddles,
  showDisks,
  showModem,
  hasModem = true,
  showPrinter = false,
  hasPrinter = false,
  configOpen = false,
  activeConfigSection = null,
  onOpenConfig,
  onColdBoot,
  onToggleScreen,
  onToggleConsole,
  onTogglePaddles,
  onToggleDisks,
  onToggleModem,
  onTogglePrinter,
  onSerial,
  onSerialNoVerify,
  onConnectIp,
  onDisconnect,
  onReconnect,
}: Props) {
  const up = conn.state === 'open'
  const [connectingIp, setConnectingIp] = useState(false)

  // --- Config dropdown menu ------------------------------------------------
  const [configMenuOpen, setConfigMenuOpen] = useState(false)
  const [coldBootConfirm, setColdBootConfirm] = useState(false)
  const coldBootDlgRef = useRef<HTMLDialogElement>(null)
  const configBtnRef = useRef<HTMLButtonElement>(null)
  const configMenuRef = useRef<HTMLDivElement>(null)
  // position: fixed, from the button's rect — inside .view-toggles on a phone
  // the bar itself scrolls (overflow-x), which would clip an absolute menu.
  const [menuPos, setMenuPos] = useState<{ top: number; right: number } | null>(null)

  const toggleConfigMenu = () => {
    if (!configMenuOpen) {
      const r = configBtnRef.current?.getBoundingClientRect()
      if (r) setMenuPos({ top: r.bottom + 6, right: window.innerWidth - r.right })
    }
    setConfigMenuOpen((s) => !s)
  }

  useEffect(() => {
    if (!configMenuOpen) return
    const close = (e: MouseEvent) => {
      const t = e.target
      if (t instanceof Node) {
        if (configBtnRef.current?.contains(t)) return
        if (configMenuRef.current?.contains(t)) return
      }
      setConfigMenuOpen(false)
    }
    const esc = (e: KeyboardEvent) => {
      if (e.key === 'Escape') setConfigMenuOpen(false)
    }
    window.addEventListener('mousedown', close)
    window.addEventListener('keydown', esc)
    return () => {
      window.removeEventListener('mousedown', close)
      window.removeEventListener('keydown', esc)
    }
  }, [configMenuOpen])

  const pickConfigSection = (tab: ConfigTab) => {
    setConfigMenuOpen(false)
    onOpenConfig?.(tab)
  }

  useEffect(() => {
    const el = coldBootDlgRef.current
    if (!el) return
    if (coldBootConfirm && !el.open) el.showModal()
    if (!coldBootConfirm && el.open) el.close()
  }, [coldBootConfirm])

  /** The menu's Cold Boot item: confirm first — it restarts the machine. */
  const pickColdBoot = () => {
    setConfigMenuOpen(false)
    setColdBootConfirm(true)
  }

  const handleIpConnect = async (target?: string) => {
    if (!onConnectIp) return
    const ip = (target ?? targetIp).trim()
    if (!ip) return
    if (target && onTargetIpChange) onTargetIpChange(target)
    setConnectingIp(true)
    try {
      await onConnectIp(ip)
    } finally {
      setConnectingIp(false)
    }
  }

  const chooser = (
    <span className="chooser">
      <button
        type="button"
        className="btn-connect-primary"
        onClick={onSerial}
        disabled={!canSerial}
        title={
          canSerial
            ? 'Open direct Web Serial link to Quercetin 20K (115200 baud)'
            : 'This browser has no Web Serial. That needs Chrome or Edge, on https or localhost.'
        }
      >
        <IconBolt /> Connect USB
      </button>
      <span className="chooser-or">or</span>
      <input
        type="text"
        className="ip-input"
        aria-label="Board IP address"
        value={targetIp}
        onChange={(e) => onTargetIpChange(e.target.value)}
        placeholder="192.168.4.1"
        onKeyDown={(e) => {
          if (e.key === 'Enter') handleIpConnect()
        }}
      />
      <button
        type="button"
        className="btn-connect-primary btn-connect-ip"
        onClick={() => handleIpConnect()}
        disabled={connectingIp}
        title="Connect over Wi-Fi to the address in the box"
      >
        {connectingIp ? 'Connecting...' : <><IconGlobe /> Connect IP</>}
      </button>
      <button
        type="button"
        className="btn-preset-ip"
        onClick={() => handleIpConnect('192.168.4.1')}
        title="The board's own Wi-Fi network, Apple2e-Q20K"
      >
        Board's network: 192.168.4.1
      </button>
    </span>
  )

  return (
    <div className="flashbar">
      <div className="flashbar-conn">
        <span className={'dot ' + (up ? 'open' : conn.state)} aria-hidden />
        <span className="state" role="status" aria-live="polite">
          {conn.transport === 'network' && up
            ? `Connected via Wi-Fi IP (${conn.detail})`
            : formatConnState(conn, baud)}
        </span>
        {conn.transport && (
          <span className="tag">
            {conn.transport === 'network' ? 'Wi-Fi' : `USB serial (${baud})`}
          </span>
        )}

        {progress && (
          <div
            className="flashbar-progress"
            onClick={() => {
              if (!showDisks) onToggleDisks()
            }}
            title={progress.detail}
          >
            <span className="flashbar-progress-label">
              {progress.drive === 7 ? 'TF Copy' : `Drive ${progress.drive}`} {progress.percent}%
            </span>
            <div className="flashbar-progress-track">
              <div className="flashbar-progress-fill" style={{ width: `${progress.percent}%` }} />
            </div>
          </div>
        )}

        {conn.state === 'idle' ? (
          chooser
        ) : conn.state === 'wrong-port' ? (
          <span className="chooser">
            <button
              type="button"
              className="btn-connect-primary"
              onClick={onReconnect}
              title="Open device picker to select another COM port"
            >
              <IconBolt /> Pick Another Port
            </button>
            {onSerialNoVerify && (
              <button
                type="button"
                className="btn-warn-action"
                onClick={onSerialNoVerify}
                title="Connect directly to the port without waiting for the board probe"
              >
                Skip Handshake
              </button>
            )}
            <button type="button" onClick={onDisconnect}>
              Dismiss
            </button>
          </span>
        ) : conn.state === 'error' ? (
          <span className="chooser">
            <button type="button" onClick={onReconnect}>
              Try again
            </button>
            {chooser}
            <button type="button" onClick={onDisconnect}>
              Dismiss
            </button>
          </span>
        ) : (
          <button type="button" onClick={onDisconnect}>
            Disconnect
          </button>
        )}
      </div>

      <span className="spacer" />

      <div className="view-toggles" role="group" aria-label="Toggle views">
        <button
          type="button"
          className={'toggle-btn' + (showScreen ? ' active' : '')}
          onClick={onToggleScreen}
          title={showScreen ? 'Hide Screen' : 'Show Screen'}
          aria-pressed={showScreen}
        >
          Screen
        </button>
        <button
          type="button"
          className={'toggle-btn' + (showConsole ? ' active' : '')}
          onClick={onToggleConsole}
          title={showConsole ? 'Hide Console' : 'Show Console'}
          aria-pressed={showConsole}
        >
          Console
        </button>
        <button
          type="button"
          className={'toggle-btn' + (showPaddles ? ' active' : '')}
          onClick={onTogglePaddles}
          title={showPaddles ? 'Hide Paddles & Gamepad' : 'Show Paddles & Gamepad'}
          aria-pressed={showPaddles}
        >
          Paddles
        </button>
        <button
          type="button"
          className={'toggle-btn' + (showDisks ? ' active' : '')}
          onClick={onToggleDisks}
          title={showDisks ? 'Hide Disk Library & Drives (Slot 6 & Slot 7)' : 'Show Disk Library & Drives'}
          aria-pressed={showDisks}
        >
          Disks
        </button>
        {hasModem && (
          <button
            type="button"
            className={'toggle-btn' + (showModem ? ' active' : '')}
            onClick={onToggleModem}
            title={showModem ? 'Hide Virtual Modem' : 'Show Virtual Modem'}
            aria-pressed={showModem}
          >
            Modem
          </button>
        )}
        {hasPrinter && onTogglePrinter && (
          <button
            type="button"
            className={'toggle-btn' + (showPrinter ? ' active' : '')}
            onClick={onTogglePrinter}
            title={showPrinter ? 'Hide Virtual Printer' : 'Show Virtual Printer'}
            aria-pressed={showPrinter}
          >
            Printer
          </button>
        )}
        {onOpenConfig && (
          <span className="config-wrap">
            <button
              ref={configBtnRef}
              type="button"
              className={'toggle-btn' + (configOpen || configMenuOpen ? ' active' : '')}
              onClick={toggleConfigMenu}
              title="System Configuration & Wi-Fi Setup"
              aria-haspopup="menu"
              aria-expanded={configMenuOpen}
            >
              <IconGear /> Config {configOpen ? '●' : '▾'}
            </button>
            {configMenuOpen && (
              <div
                ref={configMenuRef}
                className="config-menu"
                role="menu"
                aria-label="Configuration sections"
                style={menuPos ? { top: menuPos.top, right: menuPos.right } : undefined}
              >
                {CONFIG_GROUPS.map((grp, idx) => {
                  const items = CONFIG_SECTIONS.filter((s) => s.group === grp.id)
                  return (
                    <div key={grp.id} role="group" aria-label={grp.label}>
                      {idx > 0 && <div className="config-menu-sep" role="separator" />}
                      <div className="config-menu-group">{grp.label}</div>
                      {items.map((s) => (
                        <button
                          key={s.id}
                          type="button"
                          role="menuitem"
                          className={'config-menu-item' + (activeConfigSection === s.id ? ' active' : '')}
                          onClick={() => pickConfigSection(s.id)}
                        >
                          <span className="config-menu-icon" aria-hidden>
                            <ConfigSectionIcon id={s.id} />
                          </span>
                          <span>{s.label}</span>
                        </button>
                      ))}
                    </div>
                  )
                })}
                {onColdBoot && (
                  <>
                    <div className="config-menu-sep" role="separator" />
                    <button type="button" role="menuitem" className="config-menu-item danger" onClick={pickColdBoot}>
                      <span className="config-menu-icon" aria-hidden>
                        <IconPower />
                      </span>
                      <span>Cold Boot</span>
                    </button>
                  </>
                )}
              </div>
            )}
          </span>
        )}
      </div>

      <dialog ref={coldBootDlgRef} className="disk-dialog" onClose={() => setColdBootConfirm(false)}>
        {coldBootConfirm && (
          <>
            <h3>Cold Boot Machine?</h3>
            <p className="disk-meta">
              Cold Boot performs a full hardware reload and autoboot. Any unsaved work on the Apple //e will be lost.
            </p>
            <div className="dlg-actions">
              <button
                type="button"
                className="btn-disk-action danger"
                onClick={() => {
                  setColdBootConfirm(false)
                  onColdBoot?.()
                }}
              >
                <IconPower /> Cold Boot Now
              </button>
              <button
                type="button"
                className="btn-disk-action secondary"
                onClick={() => setColdBootConfirm(false)}
              >
                Cancel
              </button>
            </div>
          </>
        )}
      </dialog>
    </div>
  )
}
