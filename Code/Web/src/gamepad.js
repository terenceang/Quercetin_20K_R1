//  gamepad.js -- one reading of the first connected controller.
//
//  Two places poll the Gamepad API: the Paddles pane (components/Gamepad.tsx)
//  and the Config pane's controller tab.  Each used to map the sticks and
//  buttons itself, and they disagreed -- one set three button bits, the other
//  two, one had a deadzone and one did not -- so with both open they fought
//  over the paddle values about sixty times a second.  The //e has two paddle
//  buttons (keymap.js's PADDLE_BUTTONS is the SSOT), so there is one mapping and
//  it lives here.
import { PADDLE_CENTER, PKT_BTN_MASK, PKT_BTN_PB0, PKT_BTN_PB1, PKT_BTN_PB2 } from './protocol.js'

/** The paddle-button bits this UI drives (PB0..PB2), from the SSOT in protocol.js. */
export const PB_MASK = PKT_BTN_MASK

/** Below this the stick reads as centred; a worn pad never returns to zero. */
const DEADZONE = 0.08

/** -1..1 to the //e's 0..255 paddle range. */
function axisToPaddle(v) {
  const a = Math.abs(v) < DEADZONE ? 0 : v
  return Math.max(0, Math.min(255, Math.round(((a + 1) / 2) * 255)))
}

/**
 * Map a single Gamepad object to the //e's buttons + paddles.
 *
 * Buttons 0/1/2 drive PB0 (Open-Apple), PB1 (Solid-Apple), PB2 ($C063);
 * Left Stick (axes 0/1) and Standard Gamepad D-pad (buttons 12..15) drive
 * PDL0/PDL1, matching usb_host.c.
 *
 * @param {Gamepad} gp
 * @returns {{id: string, buttons: number, pdl0: number, pdl1: number}}
 */
export function mapGamepad(gp) {
  let buttons = 0
  if (gp.buttons?.[0]?.pressed) buttons |= PKT_BTN_PB0
  if (gp.buttons?.[1]?.pressed) buttons |= PKT_BTN_PB1
  if (gp.buttons?.[2]?.pressed) buttons |= PKT_BTN_PB2

  let pdl0 = axisToPaddle(gp.axes?.[0] ?? 0)
  let pdl1 = axisToPaddle(gp.axes?.[1] ?? 0)

  // Standard Gamepad D-pad (W3C mapping: 12=Up, 13=Down, 14=Left, 15=Right)
  if (gp.buttons?.[12]?.pressed) pdl1 = 0
  if (gp.buttons?.[13]?.pressed) pdl1 = 255
  if (gp.buttons?.[14]?.pressed) pdl0 = 0
  if (gp.buttons?.[15]?.pressed) pdl0 = 255

  return {
    id: (gp.id || 'Gamepad').replace(/\s*\(.*\)/, ''),
    buttons,
    pdl0,
    pdl1,
  }
}

/**
 * The first connected gamepad as the //e sees it, or null when there is none.
 *
 * @returns {{id: string, buttons: number, pdl0: number, pdl1: number} | null}
 */
export function readGamepad() {
  if (typeof navigator === 'undefined' || typeof navigator.getGamepads !== 'function') return null
  for (const gp of navigator.getGamepads()) {
    if (!gp || !gp.connected) continue
    return mapGamepad(gp)
  }
  return null
}

/** Whether the stick is at rest (so a caller can skip sending it). */
export function isCentred(pdl0, pdl1) {
  return pdl0 === PADDLE_CENTER && pdl1 === PADDLE_CENTER
}

/**
 * Hysteresis matching usb_host.c (pad_near): ignore +/-2 analog jitter unless
 * the axis snaps onto an endpoint (0, 255) or centre (128).
 */
export function padNear(now, last) {
  if (now === last) return true
  if (now === 0 || now === 255 || now === PADDLE_CENTER) return false
  const d = now - last
  return d < 3 && d > -3
}

/** True when a gamepad reading differs enough from the previous one to send. */
export function gamepadChanged(next, prev) {
  if (!prev) return true
  return (
    next.buttons !== prev.buttons ||
    !padNear(next.pdl0, prev.pdl0) ||
    !padNear(next.pdl1, prev.pdl1)
  )
}
