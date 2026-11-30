# Total Replay attract-mode stalls (gaming profile)

Soak test, 2026-11-19, board on COM49 / 192.168.1.208, gaming profile (debugger on, Total Replay on S7D1).
Method: every 30 min, capture the screen and sample the 65C02 PC (`dbg halt`) twice, 5 min apart. The same
frame twice = stall. Evidence PNGs/log are in the session scratchpad (`soak.log`, `soak_*.png`), not in git.

## Summary and conclusion (soak ended 2026-11-21 ~07:20 at the user's request: "consider the soak test good")

About 70 two-sample checks over roughly 48 hours, plus the first manual look. **No board fault was found**: the keyboard latch never stuck, every injected key was read by the CPU, and the S7D1 write path (`PREFS.CONF`) worked throughout. The 11 freezes below fall into five groups:

| # | Freeze | Times seen | Signature | What clears it | Board or software |
| :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | **Moon Patrol options menu** ("SPACE BAR STARTS GAME") | 18:18 (11-19), 04:39, 14:39 (11-20), 00:39 (11-21) | Monitor WAIT `$FCAA`/`$FCAC`; `NEXTATTRACT` frozen at `DHGR4.CONF` | Space starts the game, but the demo then loops back to the same menu after ~4 min and never returns to the launcher. `boot totalreplay` always works. | Software: reproduces in AppleWin (user screenshot) |
| 2 | **Unidentified space shooter** (SHIPS> 3, FUEL> 9999, planet at top) | 17:43 (11-19, invalid keys), 04:14, 14:09 (11-20), 00:09 (11-21) | Key-wait loop `$C27D`-`$C28E`; frame hash `0255f919`; `NEXTATTRACT` frozen at `SHR3.CONF` | Nothing but `boot totalreplay`. Keys, Return, letters, paddle button: all read, all ignored. Ctrl-Reset drops to the Monitor. | Probably software; **not yet tried in AppleWin** |
| 3 | **Tempest-style demo** ("DEMO (S) SOUND (H)IGHS PRESS 1234") | 21:39 (11-20) | Game code; screen keeps changing (level 3 to 13); `NEXTATTRACT` frozen at `DEVSCHRAM.CONF` for 8+ min | A single key returns to the launcher. The demo never ends on its own. | Software (demo has no natural end) |
| 4 | **Donkey Kong** start frame | 10:10 - 14:46 (11-19) | Zero-page blitter, then PC inside data (`$B808`-`$B85B`) | `boot totalreplay` | Unknown. Runaway, **never reproduced** in the following ~2 days of soak |
| 5 | **Launcher at "TYPE TO SEARCH"** | 07:20 (11-19) | `$C27F`/`$C28B` key-wait | Not a hang: a keypress during boot cancels attract mode | Expected behaviour |

Not freezes, but worth knowing so they are not mistaken for one:
- **Black frame, hash `6957a4d3`**, seen about 10 times during the soak, always with `NEXTATTRACT` moving on. It is a module transition (probably an SHR module the //e cannot render), not a stall. A screen-hash comparison alone cannot tell it from a freeze.
- **Garbled frames** (Thexder at 18:39 with a ghosted second screen, a corrupted tree/logo title at 22:44, the green/lilac Gebelli frame): transitions or double-hi-res/SHR images drawn on a //e. The position kept advancing each time.
- **Common resident PCs `$DCFF`/`$DD01`** appear in many healthy samples between modules. They are not a stall signature on their own.

**Detection rule that held up:** a stall is `NEXTATTRACT` (read from `PREFS.CONF` over `GET /api/disks/file`) not advancing across two samples 5 min apart. Screen-hash equality is a weaker second signal: it missed freeze 3 (the screen kept changing) and false-alarms on black transition frames.

**Recovery:** `boot totalreplay` (15 s) always returned to the launcher with 518 games. A single key clears freeze 3, space only starts the game in freeze 1, and nothing but a reboot clears freeze 2.

**Firmware change made during the soak (uncommitted):** console lines that are not real commands are now ignored with a warning instead of being typed into the Apple; only `type <text>` (and `hello`) reach the //e. Flashed and verified on hardware.

**Open items:** identify the shooter and find its start input; run the shooter at `SHR3.CONF` in AppleWin to see whether it freezes there too; test whether the Tempest-style demo ends by itself in AppleWin; reproduce Donkey Kong. A direct reproduction hook for the Moon Patrol menu is `NEXTATTRACT=MOON.PATROL` in `PREFS.CONF`.

## Observed stalls (full log)

| When | Game / screen | CPU (PC) | Keys / buttons tried | Result |
| :--- | :--- | :--- | :--- | :--- |
| 2026-11-19 07:20 (first look) | Total Replay launcher at "TYPE TO SEARCH" | `$C27F`/`$C28B` (80-col firmware key-wait: `LDA $C000 / BPL`) | none | Not a hang: launcher idle at the prompt. A keypress during boot cancels attract mode and leaves it here. |
| 2026-11-19 10:10 - 14:46 | Donkey Kong, level-1 start frame, BONUS 4900 | First the zero-page sprite blitter (`$0052`-`$00A0`), from 11:10 inside the coordinate table `$B808`-`$B85B` (data, not code) | none | Frozen 4.5 h. Cleared by `boot totalreplay`. **Not reproduced since.** Looks like a runaway out of the game's loop. Cause unknown. |
| 2026-11-19 17:43 - 17:49 | Unidentified space shooter, start screen (SHIPS> 3, FUEL> 9999, HI TODAY>, SCORE> 000), text window below a planet-surface HGR | `$C27D`-`$C28E`, the same key-wait loop as above | **Invalid test**: see "Test error" below | Not yet retested with working keys. |
| 2026-11-19 18:18 - 18:49 | Moon Patrol options menu ("SPACE BAR STARTS GAME") | Monitor `WAIT` (`$FCAA`/`$FCAC`) | Space/Return/letters sent with the invalid format (ignored); the paddle-button press was valid | Game then started (PCs into game code `$1A04`-`$243D`, score reset). The menu waits for input; attract mode supplies none. |
| 2026-11-20 ~04:14 (soak sample B, 04:09 sample A was Prince of Persia) | Same space shooter as 17:43 (SHIPS> 3, FUEL> 9999, HI TODAY>, SCORE> 000; planet surface on top, text window below). Frame hash `0255f919`. | `$C27D`-`$C28E` (key-wait loop, `LDA $C000 / BPL`) | **Valid numeric keys**: space(32), Return(13), A(65), J(74), K(75), 1, S, Y, ESC, P; paddle button 0 and 1 held 2 s | **Board delivers every key**: after each, `kbd_stb=0 akd=1 last_key=<the key>` (CPU read `$C000` and cleared the strobe), then `akd=0` after `keys_up`. Screen hash never changed (`0255f919`), PCs stay in the key-wait loop. **Not a board fault: the game reads keys and ignores them.** Which input it wants is unknown. Cleared by `boot totalreplay` (launcher back, 518 games). |
| 2026-11-20 04:39 - 04:45 | Moon Patrol options menu again ("SPACE BAR STARTS GAME"), frame hash `d2fd26c4` in both samples | Monitor `WAIT` (`$FCAA`-`$FCAF`), game code `$3D6F`/`$3D7B` | `{"key":32}` + `keys_up` (first valid-key test of this stall) | **Space starts the game**: `kbd_stb=0 akd=1 last_key=0x20`, hash changed to `ae16b2ab`, PCs kept moving. Confirms the 18:18 case: the game's menu waits for its start key; attract mode supplies none. Game-side, not a board fault. Cleared with `boot totalreplay`. |
| 2026-11-20 14:09 - 14:18 | **Same space shooter again** (SHIPS> 3, FUEL> 9999; hash `0255f919`, identical to 04:14) | `$C27D`-`$C28E` key-wait loop (`$C27F`, `$C28B`, `$C28E`) | None sent this time (it ignored every key at 04:14). Then `ctrlreset` (real console command) | **First stall caught with the saved-position probe: `NEXTATTRACT` stayed `SHR3.CONF` (NEXTFX `SOFT.UD.OUT`) for 7+ min (14:09 to 14:17), where it normally moves every 1-3 min.** The launcher is not advancing, so the game never returned. `kbd_stb=0 akd=0 last_key=0x20` (no key pending). **Ctrl-Reset did not return to the launcher**: it dropped to the Monitor (`6005- A=10 X=40 Y=80 P=34 S=F9`, text mode, `*` prompt), so this game does not hand back on Ctrl-Reset. Cleared with `boot totalreplay` (launcher at 14:18, 518 games, position then `NEXTATTRACT=BK`). |
| 2026-11-20 14:39 - 14:50 | **Moon Patrol options menu again** (hash `d2fd26c4`, "SPACE BAR STARTS GAME"); `NEXTATTRACT=DHGR4.CONF` unchanged between samples | Monitor `WAIT` (`$FCAA`/`$FCAC`) | `{"key":32}` + `keys_up`, then screen and `NEXTATTRACT` every 30 s for 4 min | Space started the game (Moon Patrol in play at 60 s: 1UP 000200, TIME 002). After about 4 min the game **went back to the same options menu** (hash `d2fd26c4` again at 240 s) and **`NEXTATTRACT` never moved** (`DHGR4.CONF` throughout). So one key does not get attract mode going again: this game's demo loops (menu, play, menu) and never returns to the launcher. Cleared with `boot totalreplay` (launcher; position then `ACTIONAB1.CONF`). |
| 2026-11-20 21:39 - 21:47 | **Tempest-style demo** (green web, "DEMO (S) SOUND (H)IGHS PRESS 1234"): level 03 at 21:39, level 13 at 21:44 (screen kept changing), `NEXTATTRACT=DEVSCHRAM.CONF` frozen 21:39 - 21:47 | Game code (`$84A8`/`$84A9`/`$A0B1`, then `$1910`-`$A050`) | `{"key":32}` + `keys_up` at 21:47 | **A single key returned the demo to the launcher**: 15 s later the position moved (`ACTIONAB5.CONF` at 30 s, `SHR44.CONF` at 60 s) and attract mode kept running without a reboot. This is the documented "demo returns on any key" exit. What did not happen is the "natural end of the demo cycle": the demo played 10+ levels in 5 min and had not ended after 8 min. A saved-position freeze therefore also covers demos that never end; the screen can keep changing. Not a board fault (keys read, launcher recovered). Whether AppleWin ends this demo on its own is untested. |
| 2026-11-21 00:09 - 00:25 | **Space shooter** (SHIPS> 3, FUEL> 9999, HI TODAY> 000, planet at top), `NEXTATTRACT=SHR3.CONF` frozen, screen hash 0255f919 identical in both samples | Key-wait loop `$C27D`-`$C28E` | Space, Return, A, J, K, then paddles centred with button 1 / 0 | Every key was read (`kbd_stb=0`, `last_key` followed each: 0x20, 0x0D, 0x41, 0x4A, 0x4B). Screen and position never changed; PCs stayed in `$C27D`-`$C28E`. The shooter ignores all of them, as at 04:14 and 14:09 on 2026-11-20. Third time with the same signature, still in SHR3.CONF. Not a board fault. Restored with `boot totalreplay` (launcher back). |
| 2026-11-21 00:39 - 00:50 | **Moon Patrol options menu** (HIGH 001950, 1UP 000300, TIME 005), `NEXTATTRACT=DHGR4.CONF` frozen, hash d2fd26c4 identical in both samples | Monitor WAIT `$FCAA`/`$FCAC` (menu delay loop) | Space, Return, A, J, K, paddles + button | Every key read (`last_key` followed each, `kbd_stb=0`). Space started the game (screen and PCs changed to game code `$2441`/`$3D71`); later keys moved the game on. Same signature and same `DHGR4.CONF` as the 2026-11-20 14:39 stall; also reproduces in AppleWin. Not a board fault. Restored with `boot totalreplay`. |

Games that ran cleanly through attract mode (changed within 5 min): Pac-Man clone, Ms. Pac-Man, Night Mission pinball, Shuttle
Intercept, Space Spikes, Apple Invader, Tempest-style tube shooter, Beach-Head II, Snake Byte, Star Dance, Bats in the Belfry,
Spiderbot, Mario Bros. clone, G.I. Joe, Star Craft, Moon Patrol (demo part), Millennium Leaper, Heut Tower, Cyber Strike,
Dangerous Dave, Gorgon (takes ~2 min to unpack, green/pink bars on screen meanwhile; then runs its demo).
Seen cycling normally during the 11-20/11-21 soak: Karateka, Apple Invader, Thexder, Spy Hunter, Tubeway and Tubeway II,
Labyrinth, Starmines, Crystal Castles, Dangerous Dave 3, Beach Landing, Shamus, Lode Runner, Svellas, Megabots, Short Circuit,
Criss-Cross Mountain, Trompers, Gemini Wars-style shooter, Spy vs Spy 3, Star Clones, Flip Out!, Mazy, Cyclotron, Minit Man,
Alien Ambush, The Heist, Bezoff, Aerial-style shooter, and several unidentified cave/tunnel games.

## Test error (correct this before trusting the table)

`POST /api/input` takes `"key"` as a **number** (ASCII scan code 1-255; `jint()` in `a2_api.c`). My early tests sent
`{"key":" "}` / `{"key":"A"}` / `{"key":"\r"}`: those strings do not parse, so **no key was injected**. Only `text`,
`keys_up` and the paddle/button calls took effect. The "no reaction to any key" conclusions for the 17:43 and 18:43 stalls are therefore void.

Correct forms: `{"key":32}` (space), `{"key":13}` (Return), `{"key":65}` (A), always followed by `{"keys_up":true}`.
Also: until this change, any console line that was not a real command was **typed into the Apple //e** (`usb`, `help` were typed into the running game). The firmware now ignores such lines; only `type <text>` reaches the //e (needs a firmware rebuild and flash to take effect).

## Keyboard path: what was checked

- A key sent as `{"key":65}`: `status` shows `kbd_stb=0 akd=1 last_key=0x41`. The launcher consumed it (strobe back to 0)
  and searched for "A". `{"keys_up":true}` then gave `akd=0`. `{"text":"B"}` also works. **The path delivers keys.**
- RTL (`input_controller.v`): a key sets the latch (bit 7) until the CPU touches `$C010`; packet keys hold AKD until a keys-up packet; plain ASCII (text) AKD times out after 100 ms.
- USB host (`host`): kbd=0 mouse=0 gamepad=0, 0 HID reports. **No phantom keys from USB.**
- **Real limitation:** typing is paced at a fixed 60 ms per character with no handshake (`type_task`). A program that reads slower
  than that loses keys: typing "DONKEY" into the launcher fast matched Dangerous Dave. Paced keys (`key` + `keys_up`, ~2 s apart) work: "GORGON" found Gorgon.
- None of this explains a stall that happens with no input at all.

## How attract mode is controlled (2026-11-20)

Sources: the 4cade repo (`src/ui.attract.mode.a`, README) and a read of `Machine/Disks/Total Replay v6.1.hdv`.

- **Trigger:** Esc from any other mode, or no typing for 30 s. No setting for the timeout was found; it is compiled in.
- **Order:** sequential through `ATTRACT.CONF` (not random; the order is not alphabetical, which looks random). The README says a full cycle takes several hours. The position is the `NEXTATTRACT` pref.
- **Keys while attract runs:** Return plays the game on screen; any other key goes to Search mode. A demo ends on any key or at its natural end.
- **`ATTRACT.CONF` is not a file on this image.** The module list is baked into `TOTAL.DATA` (16.5 MB; index of about 650 `.CONF` names at its tail). Changing it means rebuilding the image from the 4cade sources, which needs the whole game collection.
- **`PREFS.CONF`** (plain text, block 32293 of the image; keys `NEXTATTRACT`, `NEXTFX`, `NEXTDFX`, `NEXTSFX`, `CHEAT`) is the only editable file. The launcher rewrites it as attract mode advances.
- **The board writes it.** The SD copy differs from the repo copy, and over 10 samples 1 min apart (07:28-07:37) `NEXTATTRACT` changed 6 times: INDIE3, ACTION2049, SHR10, PEST.PATROL, DEVLUBECK, ACTIONHIJ6, EA. The write path to S7D1 works in attract mode.
- **Probe:** `scratchpad/prefs_watch.py` reads it over `GET /api/disks/file?name=&offset=&len=` (no COM port). `soak_check.py` now records `prefs` at both samples. A stall shows as `NEXTATTRACT` not advancing; the stuck module is the one just before the saved value in the observed order.

## AppleWin control (user, 2026-11-20 evening)

**Update: AppleWin froze too.** The user first reported no stalls, then withdrew that and sent a screenshot (`Moon Patrol AppleWin freeze.png`, next to this report) of AppleWin (Apple //e enhanced, 50% Color TV) stuck on the **Moon Patrol options menu** ("SPACE BAR STARTS GAME", HIGH 001950, 1UP 000300, TIME 005): the same frame as the board's Moon Patrol stalls. So **the Moon Patrol stall reproduces on a different machine: it is Total Replay's Moon Patrol module, not this board.** Still untested in AppleWin: the space shooter (SHIPS> 3, FUEL> 9999). The "so something about this board differs" paragraph below is withdrawn for Moon Patrol; the candidate list stays only in case the shooter does not reproduce in AppleWin.

Earlier text, kept for the record: Total Replay running in AppleWin was reported to show **no stalls**. This overturns the earlier reading of the Moon Patrol and space-shooter stalls as "game-side": the same image does not hang there, so something about this board differs. The board delivers keys and the S7D1 write path works, so look at what a demo's exit depends on.

From the 4cade source (`src/ui.attract.mode.a`): demos "are patched to jump back to the `|Reenter|` entry point on any key, or at the natural end of the demo cycle", and "to check joystick and memory requirements". All demos are 48K main memory only (no language card, no aux). The routines that do the checks are not in that file.

Candidate board differences to test, in order of how cheap they are:
1. **Joystick/paddle state.** The board has no joystick; what `$C061`-`$C063` and the paddle timers return when nothing is attached may differ from AppleWin. Both stalling games ask for a start key or button.
2. **Machine configuration.** RamWorks 1 MB, Mockingboard in slot 4, No-Slot Clock and CPU speed (`speed 0`) versus AppleWin's defaults. Match AppleWin to the gaming profile (or the other way) and compare.
3. **A fidelity fault** at a specific instruction. Unlikely for a loop in ROM (`$C27D`-`$C28E`), but not excluded.

Reproduction hook: the launcher's index has direct entries such as `MOON.PATROL`, so setting `NEXTATTRACT=MOON.PATROL` in `PREFS.CONF` should start that module straight away on both machines.

## Why: not established

Open, in order of what I would test next:
0. **Answered for the space shooter (04:14, 2026-11-20): keys work, the game ignores them** (see table). Next: identify the title (launcher search / `disk_titles.py`), read its manual for the start input (joystick via a real paddle read? a different key?), and check whether it needs a paddle value other than 128 on `pdl0`/`pdl1`. Until then it is a game-side wait, and a 5 min soak sample can land on it again.
1. (Superseded by 0) For the space-shooter stall: with working keys (`key` 32/13 + `keys_up`) does it respond? If yes, it is a game waiting for its start key; attract mode supplies none and the stall is the game's, not the board's. If no, read `status` while stalled: `kbd_stb` stuck at 1 means the CPU is not reading `$C000`/`$C010` correctly (board fault).
2. Find out what makes Total Replay leave a game in attract mode (timer/IRQ?). If it depends on an interrupt source (Mockingboard T1, mouse VBL) check that the profile provides it.
3. Donkey Kong: reproduce on its own (launcher search "DONKEY KONG", paced keys) and dump `$B800` around the runaway.
