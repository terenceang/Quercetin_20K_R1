// Which cards the board's FPGA image has: /api/profile's card_mask, the
// Q2E_ACTIVE_CARDS_MASK that Tools/apply_profile.py generates (CARD_MASK_BITS
// there is the order of these bits).  The Web UI hides what is not built in.
export const CARD_BIT = {
  ssc: 0,
  mockingboard: 1,
  softcard: 2,
  disk2: 3,
  prodos_hd: 4,
  diag: 5,
  mouse: 6,
  thunderclock: 7,
  grappler: 8,
  pcpi: 9,
}

/** True when the card is in the image; a null mask (not read yet, older firmware) shows everything. */
export const hasCard = (mask, name) => mask == null || ((mask >> CARD_BIT[name]) & 1) === 1

/** The drive indices (S6D1, S6D2, S7D1, S7D2 = 0..3) whose card is in the image. */
export const drivesIn = (mask) =>
  [0, 1, 2, 3].filter((d) => hasCard(mask, d < 2 ? 'disk2' : 'prodos_hd'))

/** Boot presets and the card each one boots from (a2_disk.c's presets). */
export const PRESET_CARD = { dos33: 'disk2', prodos: 'disk2', totalreplay: 'prodos_hd' }
