# Boot sequence: Q2e next to a real Apple //e

**Why this page exists.** Boot failures keep coming back, and each one has been
diagnosed from scratch. They are not one bug: the machine has three things that
can start or restart the //e (an FPGA power-on timer, the SW_RESET button, and
Copper's RESET-key packets), and a bitstream can be timing-clean yet
functionally dead. This page records what the real machine does, what Q2e does
instead, and where the two diverge. Read it before changing anything that runs
at reset.

Everything below was read from this repo's own ROM dump, RTL and firmware, or
measured on the Rev 1 board on 2026-11-09. Sources at the end.

---

## 1. A real Apple //e

### 1.1 /RESET at power-on

The IOU owns `/RESET` (active low, open drain, weak pull-up):

- At power-on the IOU drives `/RESET` low for about **33 ms**. A **Disk II
  controller in a slot extends that to ~100 ms** (the card holds the line).
- Release is not a plain timer: the IOU's SR latch clears on the **first video
  scanner overflow** (`TC`), so the CPU leaves reset on a **frame boundary**.
- After that the IOU stops driving the pin; it becomes an input. From then on
  only the RESET key (or a card) can pull it.

The IOU has two different resets: `POC` initialises the IOU once at power-on;
`/RESET` initialises everything else on every reset.

### 1.2 What the ROM does with it

`$FFFC/$FFFD = $FA62`, so the CPU starts at `$FA62`:

```
FA62  CLD
FA63  JSR $FE84      ; init text
FA66  JSR $FB2F
FA69  JSR $FE93
FA6C  JSR $FE89
FA6F  LDA $C058 / LDA $C05A      ; language-card annunciators
FA75  LDY #$09 / JSR $FBB4       ; CX-ROM dispatcher (see below)
FA7B  LDA $CFFF                  ; drop every $C8xx claim
FA7E  BIT $C010                  ; clear the keyboard strobe
FA82  JSR $FF3A                  ; beep
```

`$FBB4` is the **internal-CX-ROM dispatcher**: it executes `STA $C007`
(INTCXROM **on**) and `JMP $C100`, and the internal ROM at `$C100` is
`JMP $C213`, which dispatches on the routine index in Y. On a real //e the
slot-1 card does *not* answer this call: INTCXROM was just switched on.

Then the **warm-start test**:

```
FA85  LDA $03F3 / EOR #$A5 / CMP $03F4 / BNE cold
FA8F  LDA $03F2 / BNE use_it
FA94  LDA #$E0 / CMP $03F3 / BNE use_it
FA9B  $03F2 = 3 / JMP $E000      ; BASIC, prints "]"
FAA3  JMP ($03F2)                ; the program's re-entry vector
```

This is the whole cold/warm distinction. **The RESET key is a warm reset
whenever a program has armed `$03F2-$03F4`.** DOS 3.3 arms it: on this board
`PEEK(1010),PEEK(1011),PEEK(1012)` = `191, 157, 56` (`$BF,$9D,$38`), and the
ROM's checksum test passes, so RESET jumps to `$9DBF` and never looks at the
slots.

### 1.3 The cold-start slot scan

Only reached when the warm test fails:

```
FAB4  LDA #$C8
FAB6  STX $00 / STA $01          ; $00/$01 = $00C8, then DEC to $C7, $C6, ...
FABA  LDY #$05
FABC  DEC $01 / LDA $01 / CMP #$C0 / BEQ BASIC
FAC4  LDA ($00),Y                ; $Cx05, then $Cx03, $Cx01
FAC9  CMP $FB01,Y                ; table: $FB06=03, $FB04=00, $FB02=20
FACC  BNE next slot
FACE  DEY / DEY / BPL loop
FAD2  JMP ($0000)                ; enter the card at $Cx00
```

So, in order:

| | |
|---|---|
| Bootable-card signature | `$Cx01=$20`, `$Cx03=$00`, `$Cx05=$03` |
| Slot order | **7 down to 1** (the first match wins) |
| No match | `$FA9B`: `$03F2=3`, `JMP $E000` → BASIC, prints `]` |
| INTCXROM | must be **off** for the scan, or the internal ROM answers every page |

The signatures matter, and they were measured from the dumps in
`Code/RTL/roms/`:

| ROM | `$Cx01` | `$Cx03` | `$Cx05` | Bootable? |
|---|---|---|---|---|
| Disk II P5A (`$C600`) | `20` | `00` | `03` | **yes** |
| //e **internal** `$C600` | `50` | `A0` | `A2` | no |
| SSC 341-0065 (`$C100`) | `58` | `70` | `38` | no |

The internal `$C600` row is why the internal ROM cannot be substituted for a disk card,
and why INTCXROM's state at reset decides whether slot 6 is even visible.

### 1.4 In one line

**Power-on = cold start. RESET key = warm start once anything has armed the
vector.** A card's boot ROM is only reached on a cold start.

---

## 2. What Q2e does

### 2.1 The reset sources (RTL)

```
resb <= !rst && cpu_run && !hold_cpu && !kbd_reset_req;        a2_bus.v
cpu_run = por_done && !btn_held && ddr_ready;                  q2e.v
hold_cpu = cpu_hold || !run_ok;                                q2e.v
cpu_hold = !boot_expired && (!cold_done || !sys_run);          q2e.v
por_cnt[22] = 2^22 ticks;        // 36.6 ms
boot_expired  = boot_cnt[31] && !sys_seen;   // 18.7 s failsafe, off once Copper speaks
```

- **Copper owns the CPU's run state.** The CPU is held from configuration
  until Copper says run (`Q2E_CMD_SYS_RUN`, b1 bit 0 = 1). There is no timer
  racing the firmware: the mount, the splash and the RTC push all happen while
  the CPU is held.
- **Every release is a cold start.** Before the release the FPGA writes zero
  over `$03F2-$03F4` (the //e's warm-start vector) while the CPU is held, using
  the SoftCard's injected-cycle bus master (`cb_master` borrows the Z-80's
  port; the Z-80 is reset while RESB is low). The ROM's own `$03F2` test then
  fails and it rescans the slots. The write is three ordinary bus cycles, so
  nothing in U11 is special-cased.
- **Frame-synced release.** `run_ok` only rises on a `vbl` edge, so RESB is
  released on a video frame boundary, as the IOU's power-on reset is.
- **Failsafe.** With no firmware at all the CPU is released after 18.7 s
  (`boot_expired`). Since ROM staging the image carries no ROMs, so that
  release runs a blank ROM: it no longer gives a working //e. Once any
  `SYS_RUN` (hold or run) has been seen (`sys_seen`), Copper is alive and the
  failsafe is off — a later hold is Copper's to release.
- **A gateware reload re-boots.** An SRAM/flash load reconfigures the FPGA,
  which clears `sys_run` and the disk store; Copper does not know. The
  firmware watches for a CPU held for ~4 s with no boot in progress and
  restarts itself, re-mounts `A2CONFIG.TXT` and releases — so
  `fpga_sram_load.py <fs>` alone lands in a booted disk
  (`fpga_reload_watch`, `main.c`).
- `rst` is the bus/PLL reset: it happens at FPGA configuration and clears all
  FPGA state, **not** U11 (the CPU's SRAM keeps its contents across a reload).
  That is exactly why the vector clear exists.
- `ram_fill` writes an LFSR into the two display windows for the first 49,152
  bus clocks (~0.43 ms) after configuration, so the screen powers up "random"
  like DRAM. Everything else in U11 powers up undefined.
- `cpu_rst` (`rst || !cpu_run`) and `resb_rst` (`rst || !resb`) are separate:
  the disk **store** and the ProDOS HD take `cpu_rst`, so a mounted disk
  survives a reset ("a reset does not take the disks out"). Every other card
  takes `resb_rst`.

### 2.2 Copper's boot (firmware)

`app_main`:

1. Wait up to 500 ms for `FPGA_DONE`; if it never comes, pulse `RECONFIG_N`
   twice and retry (recovery mode, red LED).
2. JTAG IDCODE test, SD card test, start the serial loader, the modem task and
   the web input.
3. `a2_sys_hold()`, then `a2_rom_stage_boot()` — **Dynamic ROM Staging**. The
   hold comes first so a Copper restart never rewrites the ROMs under a
   running CPU. Hold and release are confirmed from telemetry's RESB and
   resent if they did not land; a release is refused while a ROM error is fatal.
   - Copper reads the ROMs the profile needs from SPIFFS (`/spiffs/roms/*.rom`, uploaded by `flash_bundle.py`).
   - Streams them over SPI (`cmd 0x47`, `Q2E_CMD_ROM_STAGING`) into the FPGA block RAMs before the CPU is released. The image carries no ROMs, so a missing one stays blank.
4. `a2_disk_init()` — **this is where the //e's boot is managed**:
   - `a2_sys_hold()` holds the CPU through the FPGA handshake,
   - draws the splash if enabled (the whole hold is available to it): the
     720 x 480 framebuffer with active slot profile, network/IP, board security code, drive status, and RTC time when the FPGA image has it (decision 45), else
     mixed hi-res,
   - mounts the four drives (uploads WOZ images),
   - with the splash on, `app_main` waits for the Wi-Fi join, shows the
     address (and holds it 5 s) or why the join failed, waits up to 3 s for
     NTP and writes it to the RTC, and shows the clock time and its source,
   - `a2_disk_boot()`: pushes the RTC, then `a2_sys_run()`.

`a2_reset_cold()` is the same hold/release pair, used by the console's
`reset`/`coldreset`, the boot presets and the API. It is **not** a RESET key
press: the keyboard reset stays for `ctrlreset`, which is the authentic warm
reset. (The old code pressed RESET with Open Apple held and claimed that forced
a cold start — Open Apple does nothing of the sort; the cold/warm decision is
the ROM's `$03F2-$03F4` test.)

The FPGA exposes the handshake state in telemetry byte 12, which was hardwired
zero before: `{cb_st[2:0], cb_master, cold_done, sys_run, boot_expired, bus_ack}`.
The console's `disks` prints it as `tidx=NN`; it is the only view of the boot
sequence without a debugger.

---

## 3. Where they diverge (2026-11-09 audit), and what it cost

The first four rows were the open findings; all four are now fixed (section 4).

| # | Real //e | Q2e as found | What it caused | Now |
|---|---|---|---|---|
| 1 | `/RESET` ~33-100 ms, released on a video frame | RESB held **2.34 s** by a fixed timer, then a RESET-key pulse from Copper | The CPU could be released before Copper was ready (slow/absent SD, a big WOZ). The splash got only the window between `splash_start()` (~1.9 s) and 2.34 s, ~0.1-0.4 s. The boot was scheduled, not handshaked | Fixed: Copper owns the hold; release is frame-synced |
| 2 | Cold start only at power-on; RESET is warm when `$03F2-$03F4` are armed | `coldreset`, `boot <preset>`, `/api/sys/reset` and `/api/boot restart` all sent the RESET key, and nothing cleared the vector | **Measured:** `PEEK(1010..1012)` = `191,157,56`; after `unmount s6d1` + `coldreset` the screen and DOS were untouched (warm start). After DOS had run, no firmware reset could rescan the slots — only a power cycle. The Web UI's "restart" was not a cold boot of the //e | Fixed: the FPGA clears `$03F2-$03F4` on every release |
| 3 | Open Apple at reset is inert (both apples runs the self-test) | `a2_reset_cold` held Open Apple for 150 ms and the comment claimed it forced a cold start | Harmless (bit 0 only) but wrong, and one bit from the self-test | Fixed: the RESET key is no longer part of a boot; `ctrlreset` keeps it |
| 4 | One reset authority; release tied to the video scanner | Three authorities OR'd (POR timer, SW_RESET/`ddr_ready`, RESET key); no ready handshake | Boot timing depended on ESP32 scheduling, not on the machine being ready | Fixed: one owner (Copper), failsafe only until it first speaks |
| 5 | Cards see `/RESET` | Disk store + HD see `cpu_rst` only | Deliberate (mounts survive a reset), but a reset does not re-evaluate what is mounted | unchanged (by design) |
| 6 | A card's `$C8xx` claim is dropped by `$CFFF` | Same (`s1/s2/s7_c8_active`, cleared by `$CFFF`) | matches | ok |
| 7 | A boot is judged by booting | `Tools/board_smoke.py` checked RESB high, DDR3, 24 text rows and a mounted drive | A functionally dead bitstream passed. 2026-11-09: `place_option 2` closed at 121.213 MHz and never synced one nibble; `place_option 3` at 117.046 MHz booted DOS 3.3 | Fixed: `board_smoke.py --expect-track N` (head >= N, motor off) |

### 3.1 The 1-in-256 cold boot

At power-on `$03F2-$03F4` are undefined U11 content. The ROM's warm test passes
with probability 1/256 per byte combination, so roughly **one power-on in 256**
warm-started into a random address instead of cold-starting. It leaves no
trace. The vector clear now runs on every release, so this cannot happen.

---

## 4. What was implemented (2026-11-09)

1. **One boot owner.** `Q2E_CMD_SYS_RUN` (0x45, b1 bit 0) is Copper's hold /
   release. RESB stays low from configuration until Copper has mounted the
   drives and pushed the RTC. No timer races the firmware.
2. **A cold start on every release.** Three injected bus cycles write zero over
   `$03F2-$03F4` while the CPU is held. The ROM's warm test then fails and it
   rescans the slots — so `coldreset`, the boot presets, a Web UI restart and
   an ESP32 restart all reboot the mounted disk instead of resuming the old
   program. (`ctrlreset` is still the authentic warm reset.)
3. **A frame-synced release.** `run_ok` waits for a `vbl` edge, as the IOU's
   power-on reset does.
4. **The splash fits.** The hold lasts until Copper releases, so the artwork
   and the drive rows are on screen for the whole mount (and the whole Wi-Fi
   join when the splash is on), not 0.4 s of it.
5. **Comments match the hardware.** Open Apple's "cold start" claim is gone;
   the POR is documented as 36.6 ms; the API restart says what it does.
6. **The boot test requires a boot.** `board_smoke.py --expect-track 2`
   requires the head to have reached track 2 with the motor off. A clean Fmax
   is still necessary, not sufficient: this design sits on a placement cliff.

### 4.1 What is still open

- **No timing margin.** The release build closes at ~115 MHz against a
  114.546 MHz constraint (0.3%), and a 2-LUT change can flip the fit from
  "boots" to "dead". Any RTL edit needs a fresh build, a flash and a boot test;
  don't reuse an older `.fs`.
- `board_smoke.py --expect-track` reads the `disks` console output; the REST
  API does not expose the head yet.

---

## 5. Current state and the known-good recipe

- `Code/RTL/tools/build_q2e.tcl`: `place_option 3` (the option that both closed
  timing and booted for this source; 4 closed at 114.867 MHz on an earlier
  revision and booted, 2/3/5 missed after later edits — the sweep is a lottery,
  re-run it after RTL changes).
- FPGA: `q2e` built from `rev1`; ESP32: release firmware (rebuilt from this
  tree, `Code/Firmware/.pio/build/esp32-s3-wroom-1-n16r8/firmware.bin`).
- `A2CONFIG.TXT`: `S6D1=/sdcard/Disks/DOS33.woz`, S6D2/S7D1/S7D2 empty.
- Verified on 2026-11-09:
  - power-on cold boot: screen clears, `APPLE II`, `DOS VERSION 3.3 SYSTEM
    MASTER`, `]`; head at track 6.00, motor off;
  - **ESP32 restart** (the old warm-start case): same cold boot, disk re-boots;
  - **`coldreset`** at the DOS prompt after `PRINT 999`: screen clears, DOS
    re-boots (999 gone), head to track 6;
  - **`ctrlreset`**: the marker line survives (warm start, as on hardware);
  - boot-state probe: `disks` → `tidx=12` (`cold_done=1, sys_run=1,
    boot_expired=0`) after a successful boot.

Bisect evidence for the 2026-11-09 regression (same disk, same firmware, only
the FPGA image changed):

| Image | Result |
|---|---|
| `94f1ee7` (pre-SSC) | boots, head to track 6 |
| `8ea3882` (SSC 6551, no card ROM) | boots, head to track 6 |
| `2e74ead` (SSC card ROM, place 2) | dead: CPU spins in the Disk II read loop at `$C661`, head stays at 0 |
| `2e74ead` (SSC card ROM, place 3) | boots, head to track 6 |

---

## 6. Checklist for the next boot failure

1. **Screen:** the banner (cold start) or the previous program (warm start)?
   With this build a release is always a cold start; an unchanged screen now
   means the release never happened (`tidx` shows `cold_done=0` or
   `sys_run=0`).
2. **`disks` diagnostics:** head track and motor. Track 0 + motor on = the boot
   ROM is spinning in the read loop; track >= 2 + motor off = it loaded.
   `tidx=NN` is the boot FSM: bit 3 `cold_done`, bit 2 `sys_run`,
   bit 1 `boot_expired`, bits 7..5 `cb_st`.
3. **Boot log:** `Releasing the CPU (cold start...)` must come after
   `A2 drives mounted`. If it never appears, Copper never got to
   `a2_disk_boot` and the 18.7 s failsafe is the only release.
4. **A new bitstream is guilty until it boots.** Rebuild, flash, and run
   `Tools/board_smoke.py COM49 --expect-screen "]" --expect-drives s6d1
   --expect-track 2`. This design sits on a placement cliff; a green Fmax
   proves nothing (section 3, row 7).
5. For anything new in a slot, check its `$Cx01/$Cx03/$Cx05` against
   `20/00/03`; a card that matches will be booted when the disk is absent.
6. `ctrlreset` is the warm reset by design. If a test expects a *reboot*, use
   `coldreset` (or restart the ESP32), not `ctrlreset`.

---

## 7. The reset matrix (cold and warm, per environment)

`Tools/reset_matrix.py` is the bench test for the reset contract. It mounts
each image, does a cold reset, and then a Ctrl-Reset, and checks both halves:

```
C:\Users\teren\.platformio\penv\Scripts\python.exe Tools/reset_matrix.py COM49 192.168.1.208
```

| Environment | Cold reset | Warm reset (Ctrl-Reset) |
|---|---|---|
| BASIC (no disk) | `Apple //e` + `]`, no disk mounted | the probe line and its answer survive, and the ROM prints a fresh `]` |
| DOS 3.3 (`DOS33.woz`) | boot banner, `]` prompt | the probe survives (DOS's `$03F2` vector) |
| ProDOS (`ProDOS_2_4_2.woz`) | Bitsy Boot menu | the menu resumes unchanged (Bitsy hooks reset) |
| MECC (`ComputerInspector (MECC 1.0).woz`) | Computer Inspector menu | the program does **not** hook reset, so Ctrl-Reset cold-boots it; the menu is back in ~4 s |

Last run (2026-11-09, Rev 1, COM49): **PASS** on all four, cold and warm. The
tool also proves the reset happened: it samples `resb` over a keep-alive HTTP
connection, because a lost RESET packet would otherwise look exactly like a
program that resumed. (A fresh TCP handshake costs ~140 ms, longer than the
100 ms pulse — use the keep-alive, not `urllib` per request.)

### 7.1 The eject bug this test found

`unmount` did nothing to the FPGA. Two separate faults in
`a2_disk_eject_woz` (`a2_disk.c`):

1. The FPGA only acts on a `Q2E_CMD_WOZ_CHUNK` frame when byte 5 (count) is
   non-zero, so the original zero-count eject frame was dropped and the drive
   stayed `present` — the ROM kept booting a disk that had been "ejected".
2. Fixing that with a one-byte frame was worse: the store pairs bytes into
   DDR3 words and carries a half word between frames (`up_hold`/`up_have`), so
   an **odd** count shifts the pairing and the *next* mount lands one byte off,
   producing a garbage image (the boot then hangs at track 0).

The eject now sends an even, two-byte chunk at `0x0FFFF0` (past any 1 MB
image) with the BAD flag, so it both clears `present` and leaves the byte
pairing balanced. Runtime `unmount` → `mount` → cold boot is verified.

---

## Sources

- The //e ROM listing quoted here is generated from `Code/RTL/roms/apple2e_rom.hex`
  and `Code/RTL/roms/disk2_p5a.hex` (both are dumps of the real ROMs).
- IOU/MMU power-on and `/RESET` behaviour:
  `frozen-signal/Apple_IIe_MMU_IOU`, `Documentation/Understanding_IOU_MMU/reset-and-power-on.md`.
- Q2e side: `Code/RTL/src/q2e.v` (POR, hold, `ram_fill`),
  `Code/RTL/src/a2_bus.v` (RESB, `cpu_rst`/`resb_rst`, slot decodes, `d_out`),
  `Code/RTL/src/input_controller.v` (RESET key), `Code/Firmware/src/main.c`
  (boot steps), `Code/Firmware/src/a2_disk.c` (splash, mount, `a2_disk_boot`),
  `Code/Firmware/src/a2_web_input.c` (`a2_reset_cold`/`a2_reset_warm`).
- Bench measurements 2026-11-09, Rev 1 board, COM49 (place-2/place-3 bisect,
  `PEEK(1010..1012)`, warm vs cold reset, DOS 3.3 boot).
