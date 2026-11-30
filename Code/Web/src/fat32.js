// ============================================================================
//  fat32.js -- 8.3 names, and the shape of a listed file.
//
//  This module used to be a whole FAT32 implementation: a `Fat32` class over a
//  block device, `mkfs`, and a `memoryDevice`, because the page listed the SD
//  card itself through the debugger's raw-sector commands.  Those commands no
//  longer exist -- the board owns the card and lists /sdcard/Disks over
//  /api/disks -- so only the name handling survived, and the rest was dead code
//  that still described a protocol nothing implements.
//
//  The 11-byte short name ("GAME    DSK") is what A2CONFIG.TXT stores, because
//  that is what the board's own path lookup uses.
// ============================================================================

/**
 * @typedef {{
 *   name: string, short: string, size: number, cluster: number, attr: number,
 *   dir: boolean, slots: { lba: number, off: number }[],
 *   wozVersion?: number, fragmented?: boolean,
 * }} DirEntry
 * `name` is the long name when there is one, `short` the 11-byte 8.3 form
 * ("GAME    DSK").
 */

/** "GAME.DSK" -> "GAME    DSK", or null if it is not a legal 8.3 name. */
export function to83(name) {
  const m = /^([A-Z0-9!#$%&'()\-@^_`{}~]{1,8})(?:\.([A-Z0-9!#$%&'()\-@^_`{}~]{1,3}))?$/.exec(name)
  return m ? m[1].padEnd(8) + (m[2] ?? '').padEnd(3) : null
}

/** "GAME    DSK" -> "GAME.DSK" */
export const from83 = (s) => s.slice(0, 8).trimEnd() + (s.slice(8).trim() ? '.' + s.slice(8).trim() : '')
