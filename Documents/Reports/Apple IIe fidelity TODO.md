# Apple //e fidelity — TODO and findings

**Date:** 2026-11-10 · **Scope:** static review of the //e core in `Code/RTL/src` (`a2_bus.v`,
`video_generator.v`, `machine_ram.v`, `input_controller.v`, `disk2/*`, `z80_softcard.v`, `ssc.v`,
`nsc_clock.v`, `thunderclock.v`, `mockingboard.v`, `prodos_hd.v`) and the top level `q2e.v`,
against the //e Technical Reference / *Understanding the Apple IIe* behaviour as implemented by
AppleWin (`NTSC_CharSet.cpp`, `LanguageCard.cpp`), plus the existing audits in this folder.

**Method:** read-only code review. No board runs, no builds, no bench runs. "Verified" below means
checked against the RTL and (where noted) the AppleWin/UTAIIe reference; it does not mean measured
on hardware.

**Verdict in one line:** the chipset (MMU, language card, soft switches, char-ROM map, CPU/raster
timing, Disk II bit stream) is high fidelity; the seams are the floating bus / beam sync, PHI2
stretch on DDR3, the fixed Rev 1 card set, a few IOU/input gaps, and the behavioural card models.

---

## 1. Confirmed strengths (do not regress)

- [x] 65-cycle line, 64 short (14-dot) + one 16-dot 65th cycle → 912 dots, 1.0227 MHz average —
      `a2_bus.v:242-299`.
- [x] Address decode at the last low tick; D driven from rise+1 to fall+2; side effects at the fall —
      `a2_bus.v:33-35, 407-451`.
- [x] `$C011-$C01F` D7 status map, `$C010` keyboard latch/AKD, `$C010` strobe clear —
      `a2_bus.v:877-898`.
- [x] Language card: two-read pre-write, even-switch write-protect, A3 bank select, A12 XOR remap,
      reset = read ROM / write-protect / bank 2 — `a2_bus.v:1104-1114`; matches AppleWin
      `kMemModeInitialState = MF_BANK2` (INTCXROM off at reset).
- [x] Aux routing: ALTZP for ZP/stack + LC, 80STORE forcing PAGE2 in **both** directions,
      RAMRD/RAMWRT for `$0200-$BFFF`, text/hires page-1 exceptions — `a2_bus.v:347-393`;
      pinned by `sim/tb_mmu.v`.
- [x] Char-ROM address function matches UTAIIe Table 8.3 (AppleWin `userVideoRom4K`), including the
      `$20-$3F` inverse-block quirk and the 2 KB use of the 4 KB ROM — `video_generator.v:153-163`.
      No change needed.
- [x] Text/HGR/lores/DHGR/DLR address interleave, page 2, 80STORE display page, mixed mode, flashing,
      ALTCHARSET/MouseText — `video_generator.v:57-141`.
- [x] HGR bit-7 one-sample delay; DHGR aux-then-main with phase+1 — `video_generator.v:225-251`.
- [x] Disk II: 4 µs bit cells, self-sync, 8-cycle latch window, MC3470 noise, quarter-track stepper,
      motor one-shot, WP sense, P5A ROM — `disk2/disk2_card.v`.
- [x] Slot decode: INTCXROM / SLOTC3ROM / INTC8ROM, `$C800` "last card touched", `$CFFF` release —
      `a2_bus.v:801-805, 918-930, 1049-1073`.
- [x] SoftCard four-window map, `$C500` byte switch, consumed handoff access, TV80 at 2.045 MHz —
      `z80_softcard.v`.
- [x] Authentic ROM images with CRC/line-count gating — `roms/roms.csv`.

---

## 2. TODO — priority order

### P0 — fidelity defects worth fixing

- [x] **Floating bus reads the Apple raster, not the HDMI fetch.** — **Done 2026-11-10.**
      `a2_bus.v` latches the byte at the Apple scanner address (H = `sc_col & 0x3F`, V = `sc_line`)
      for the live text/lo-res or hi-res mode and page, including H 40-63 holes/following row and
      V 192-261 VBL; 80-column/DHGR return the main byte. The fetch uses the main-RAM CPU port in
      PHI2 low with a registered select/latch, and the DDR3 address is built one tick after decode
      from the registered cycle. `tb_floating_bus` covers text/lores/HGR/DHGR, page 1/2, HBlank,
      VBL, 80-column, `$C019` and the MECC double-read slot check. **Board 2026-11-11:**
      `Tools/disk_smoke.py COM49` 62/62 PASS, including the fidelity boot (PASS banner, motor off).
      Both images close: `q2e` 115.557 MHz, `q2e_developer` 115.245 MHz.
      `06-fpga-core-video.md:150` and PRD 17 decision 41 are updated.

- [x] **PHI2 stretch measured (2026-11-10).** `sim/tb_phi2.v` measures the high phase in
      clk_bus ticks: main block RAM, U11 SRAM, and an aux window with a **10-tick** DDR3 command are
      all **56 ticks (488.9 ns)** — no hold at 1.023 MHz; a synthetic **70-tick** DDR3 stall
      stretches the phase to **76 ticks**, so the mechanism is real but needs a refresh/row-miss-class
      stall to fire. Decision: no RTL change; the real arbiter's normal command latency is inside the
      high phase, and the worst case is bounded/documented. `tb_phi2` is the regression.

### P1 — IOU / input completeness

- [x] **Skipped by owner (2026-11-10): cassette output `$C020-$C02F`.** `$C03x` speaker remains.
- [ ] **Deferred (2026-11-10): annunciators 0-2 `$C058-$C05D`** — no consumer/pin in Rev 1; add with
      a Wing that routes the game I/O connector. AN3/DHIRES remains.
- [x] **Recorded limitation: paddles 2-3.** `input_controller.v` implements `pdl0`/`pdl1` only;
      Copper/Web UI provide two axes. Keep the docs at "2 paddles" until the Carbon Wing game port.
- [x] **Done (2026-11-10): PTRIG is `$C070` only.** `input_controller.v` compares the full `$C070`
      (`io_addr == 8'h70`); `$C07E/$C07F` IOUDIS writes no longer fire the one-shots.
      `tb_input_controller` checks both.
- [ ] **Deferred (2026-11-10): IOUDIS gating of `$C058-$C05F`.** `a2_bus.v` still decodes the IOU
      switches; `$C07F` returns DHIRES in bit 7. Re-check against the 80-column firmware before
      gating, as the plan requires.

### P1 — card-model accuracy

- [x] **6551 command/interrupt decode (decision 39).** **Applied 2026-11-10.** Datasheets on file
      (`Documents/Datasheets/Synertek 6551 ACIA.pdf`, `WDC W65C51N.pdf`); `ssc.v` now uses
      `rx_irq_en = !cmd[1] && cmd[0]`, `line_irq_en = !cmd[1]`, no TX IRQ, and active-low DCD/DSR
      status bits. `tb_ssc` writes `$09`/`$19` and expects 0 for asserted lines. The
      `Q2E_SSC_ST_DSR/DCD` comments were corrected. Both images close.
- [ ] **Disk II sequencer fidelity.** `disk2_card.v:196-208` models an 8-cycle latch hold and
      `sr <= 0` self-sync. It is tuned to P5A/RWTS polls and documented, but it is not the P6
      shift-register behaviour. If a copy-protected title fails, this is the first place to look.
      **Harness added 2026-11-10:** `Tools/disk_titles.py` boots each image and captures the screen,
      text page and head track for review; `Tools/disk_smoke.py` covers DOS/ProDOS/fidelity
      functionally. **Board 2026-11-11:** Lode Runner (DOS 3.3 `.dsk` → `.woz`) boots to the game
      screen (head 12, motor off); the capture is the proof. The copy-protection title set beyond
      this is pending.
- [x] **Mockingboard O14 audible speech (2026-11-11).** `ssi263` is driven by the chip's own
      phoneme ROM: 64 x 29 bits read off the SSI-263P die, vendored as `src/ssi263_rom_bits.csv`
      (from tgeczy/ssi263-speech, MIT) and decoded by `Code/RTL/tools/gen_ssi263_table.py` into
      `src/ssi263_phonemes.vh` — F1/F2/F3 coefficients on Casso's SC-01A capacitor fit, separate
      voice/fricative amplitudes, and the datasheet pitch law over the 12-bit inflection split
      across regs 1 and 2. Three one-pole sections, fricative branch after F1, mixed equally into
      both channels; `tb_audio` checks a vowel and a fricative are audible, PA is silent, CTL=1
      silences, and the phoneme survives a machine reset. It is not the five-pole analog filter, so
      the `/rom/ssi263.bin` sample bank remains an optional exact-timbre upgrade. **Board listen
      test still needs an ear:** `python Tools/speak_test.py COM49 --phrase` types a BASIC
      sequencer that says "hello" from ROM codes (0x2B HVC, 0x0A EH, 0x20 L, 0x11 O).
- [x] **Mockingboard Votrax SC-01 speech (2026-11-14).** Added MAME-exact `votrax_sc01` on VIA 0 Port B + `CB2`/`CB1` (`~745 kHz`, `CLK_DIV = 2768`, 2 BSRAMs `f2v_ram`/`f2n_ram`, `25×18` DSP MAC). Verified on-board with `MockingboardDemo.woz` (Speech Demonstration `C`). `default` and `developer1` are both at `46/46` BSRAM with it.
- [ ] **Mockingboard O19.** 6522 timer corner cases (one-shot T1 reload, timers through RESET),
      SSI-263 channel routing, NP = 0, E = 0: all need a real card; the list is PRD 17.3 O19.
      mb-audit v1.61 quick audit (`Machine/Disks/mb-audit-v1.61.po`, mounted on S7D1) passed on the
      board 2026-11-15: "All tests passed (total=$0003A5)", reset tests included.
- [ ] **RTC realism (optional).** Both RTCs time from Copper's virtual clock; no battery/calendar
      chip. If a title probes for chip-specific century/leap behaviour, add it to `nsc_clock.v` /
      `thunderclock.v` rather than Copper.

### P2 — system / documentation

- [ ] **Correct/annotate the PRD's floating-bus claim** — `Documents/PRD/06-fpga-core-video.md:150` says the
      FPGA tracks `$H/$V` and returns the beam fetch; the RTL does not (`a2_bus.v:911-914`). Fix the
      doc or the RTL (P0 above).
- [ ] **Record the power-on RAM gap** — only the block-RAM display windows are LFSR-filled
      (`q2e.v:207-219`); U11 is real SRAM and aux DDR3 keeps its contents. Add one line to PRD 17
      alongside the splash decision.
- [ ] **Record the W65C02S-vs-NMOS point for "Original" ROM mode** — the original 1982 //e used a
      6502A; the gateware is always a 65C02 (illegal opcodes, WAI/STP, decimal-mode edges differ).
      PRD 2.2.1.1 already notes illegal opcodes; extend it to "original mode is a CPU hybrid".
- [ ] **Document the "no Rev 1 slot bus" consequence** in the user-facing README (fixed slot map;
      real cards need Rev 2 Wings), if not already there.
- [ ] **Add a video/char-ROM regression** — the colour decoder has no unit bench
      (`video_generator.v:300` says `a2_screencap.c`'s `pal_rgb()` must be kept in step by hand).
      Consider a small `tb_video` that renders a known text/HGR/DHGR cell and checks a few pixels.

---

## 3. Accepted deviations (no action unless a title needs them)

- Boot splash + Copper boot handshake (PRD 17 decision 30) — not //e behaviour, off by default.
- RESET button colour-bar/hold mode (`q2e.v:221-229, 548, 728`) — bring-up diagnostic.
- `$C500` exact byte decode for the SoftCard (decision 32) — emulators switch on the page.
- Fixed card set per machine profile (`Machine/Profiles/*.json`): SSC 1, Thunderclock 2, Mockingboard 4,
  Disk II 6, ProDOS HD 7, and the SoftCard 5 in the `cpm` profile only; no slot selection at runtime
  (decisions 36 and 61, no OSD).
- ProDOS HD is a custom card, not a vintage one.
- Colour/audio are models (two NTSC-inspired modes, cone/DC speaker model); no analogue composite
  simulation, no dot crawl/ghosting/overscan.
- No PAL, no IIgs (non-goals).
- Turbo is real as of decision 62: 1.023 / 3.58 / 7.16 MHz from the Web UI *CPU Speed* dialog or
  the console `turbo` command, with FR1.1's disk auto-slow. Only those three steps (no 2.045 MHz
  half-step), and nothing for software that measures cycles at run time.

---

## 4. Software implications (for regression planning)

| Works | May break | Cannot work |
|---|---|---|
| DOS 3.3, ProDOS 2.4, Total Replay, CP/M (SoftCard 2.20B/2.23), 80-col/LC software, Mockingboard music, Thunderclock/NSC time, SSC registers, WOZ floppies, paddles 0-1/buttons | Beam-sync demos, floating-bus copy protection, cycle-counted aux/LC timing, cassette/AN0-2/paddles 2-3, exact 6551 IRQ behaviour, illegal-NMOS-opcode software on the Original ROM | Real cards in Rev 1 slots, PAL, IIgs modes, physical keyboard/gameport (Rev 2 Carbon Wing) |

---

## 5. Verification coverage (existing)

`tb_mmu`, `tb_boot`, `tb_machine_ram`, `tb_sram_ctrl`, `tb_video_cfg`, `tb_capture`, `tb_keyboard`,
`tb_input_controller`, `tb_disk2`, `tb_ramworks`, `tb_prodos_hd`, `tb_softcard_handoff`,
`tb_softcard_boot`, `tb_t80_smoke`, `tb_mockingboard`, `tb_audio`, `tb_ssc`, `tb_nsc_clock`,
`tb_clk_card`, `tb_full_system`, `tb_cpu_test`, `tb_floating_bus`, `tb_phi2`.

**Status 2026-11-11:** the floating bus has a dedicated bench (`tb_floating_bus`) and a board gate
(`Fidelity.woz`: `disk_smoke.py COM49` 62/62 PASS, including the PASS banner). Both images close:
`q2e` **115.557 MHz** and `q2e_developer` **115.245 MHz** (`place_option 4`). The 6551
decode, PTRIG and the disk/NSC/SSC timing fixes are in; the developer image is no longer
debugger-limited after the SoftCard multicycle and the 4-way placement re-sweep. `tb_cpu_test`
fails, but it compiles only `cpu_test.v` + the 65C02 model (no `a2_bus`), so it is a pre-existing
standalone failure, not a regression from this work.

**Gaps:** no video/char-ROM pixel bench; no PHI2-duration assertion; Disk II copy-protection
regression set not enumerated.
