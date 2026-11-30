# Silicon — FPGA Gateware Architecture & Implementation

**Silicon** is the Gowin FPGA gateware implementation of Project Quercetin //e 20K (Q2e). Synthesized for the **Sipeed Tang Primer 20K** SO-DIMM FPGA module (**Gowin GW2A-LV18PG256C8/I7**), it implements an authentic Apple //e computer driving an external physical **WDC W65C02S** microprocessor, paired with high-speed DDR3 mass storage, HDMI video output, and a 28.6 MHz SPI link to **Copper** (ESP32-S3).

---

## Hardware Target & Specifications

- **Device**: Gowin GW2A-LV18PG256C8/I7 (18K LUTs, 46 BRAMs, internal PLLs, high-speed DDR3 PHY)
- **Module**: Sipeed Tang Primer 20K SO-DIMM Module
- **Mainboard**: Quercetin //e Rev 1 custom 4-layer PCB
- **Physical CPU**: External WDC W65C02S in `U12`, clocked at 1.023 MHz by `a2_bus`'s PHI2
- **RAM**: 128 MB DDR3-800 SDRAM on the Tang Primer SO-DIMM module (aux RAM and the disks), plus the fitted 128 KB SRAM `U11` (the RAM the CPU owns: the language card and the CPU-only main ranges)
- **Display**: HDMI 720×480p60 with audio
- **Companion Link**: 28.636 MHz hardware SPI slave link to ESP32-S3 (Copper)

---

## Architecture Overview

```
 W65C02S     <-> a2_bus.v        PHI2, RESB, A, D, R/W; soft switches, language card
 Main RAM        a2_bus.v        display windows only: 18 KB BSRAM, second port read by the video
 Main CPU RAM    machine_ram.v   U11: $0000-$03FF, $0C00-$1FFF, $6000-$BFFF, and the language card
 RAMWorks 1MB    a2_bus.v        16 x 64 KB aux banks in DDR3 (0x0100_0000), latched via $C073 (invariant)
 Clock           a2_bus.v / nsc_clock.v   Configurable RTC: Dallas NSC (default), ThunderClock, or None
 ROM Staging     q2e.v           Dual-port BRAMs for System, Font, Disk II, SSC, Mouse, ThunderClock, Diag, Grappler+ (SPI 0x47)
 Aux, disks      ddr3_port.v     arbiter over the Gowin DDR3 IP; see the memory map below
 Slot Backplane  a2_slots.v      Modular backplane interconnect for slots 1, 2, 4, 5, 6, 7 (q2e_cards_cfg.vh)
 Slot 1          ssc.v           Super Serial Card (6551 ACIA + 2 KB ROM)
 Slot 2          a2_slots.v      Empty (floating bus), Super Serial Card, or Apple II Mouse Card
 Slot 4          mockingboard.v  Mockingboard C (two 6522s, two AY-3-8910s, two SSI-263s, Votrax SC-01), or Apple Mouse
 Slot 5          z80_softcard.v  Microsoft Z-80 CP/M SoftCard (T80 core) in the cpm profile only, or empty (decision 61)
 Slot 6          disk2/          Disk II card and WOZ store, played a bit at a time from DDR3
 Slot 7          prodos_hd.v     ProDOS Hard Disk block device & SmartPort, or 1983 Diagnostic Card (diag_card.v)
 Core clocks     a2_bus.v        PHI2 and the CPU speed ladder (1.023 / 3.58 / 7.16 MHz, SPI 0x49)
 Video           video_generator.v -> hdmi/   every mode through one NTSC decode; colour TV, phosphor and scanline settings from SPI 0x43
 Boot splash     fb_video.v      720 x 480 8-bit framebuffer from DDR3 Region 3 while the CPU is held (SPI 0x44, 0x46)
 Audio           audio_mix.v     speaker + Mockingboard to HDMI and the PCM5102A
 Copper link     spi_frame.v, dispatcher in q2e.v, q2e_protocol.vh
 Input           input_controller.v  keyboard, paddles, resets, and mouse packets (0xFF 0x05)
```

---

## Clock Tree

| Clock | Rate | From | Use |
| :--- | :--- | :--- | :--- |
| `clk_bus` | 114.545 MHz | 14.31818 MHz oscillator × 8 | CPU bus, slots, SPI (SCK = `clk_bus`/4). 8 ticks per 14M dot |
| `clk_pixel` | 27 MHz | SOM 27 MHz | Video, HDMI, I²S |
| `clk_tmds` | 135 MHz | SOM 27 MHz × 5 | TMDS serialisers |
| DDR3 | 400 MHz, 100 MHz IP clock | SOM 27 MHz | Gowin DDR3 IP |

PHI2 is a register in `a2_bus`, so every bus event is a tick count from a PHI2 edge (the top of `a2_bus.v` has the table).

---

## CPU Memory Map (U11 fitted, phase S2)

The RAM the CPU owns is the fitted SRAM `U11`, wired with its address pins on the CPU bus and only `A12`/`A16` driven by the FPGA (PRD 2.2.2.1). Block RAM holds the two display windows only, because the video needs a read port the CPU cannot see; they are stored at a compacted index (`mem_idx` in `src/a2_bus.v`).

| Range | Where | Notes |
| :--- | :--- | :--- |
| `$0000-$03FF` | U11 | zero page, stack, keyboard buffer |
| `$0400-$0BFF` | BSRAM | text page 1/2 — video reads port B |
| `$0C00-$1FFF` | U11 | |
| `$2000-$5FFF` | BSRAM | hi-res page 1/2 — video reads port B |
| `$6000-$BFFF` | U11 | DOS, ProDOS and BASIC programs |
| `$C000-$CFFF` | — | I/O, slot ROM, internal ROM |
| `$D000-$FFFF` | U11 | language card (both banks), or the system ROM when it is switched out |

A U11 cycle never holds PHI2 — it is a 10 ns SRAM access timed by `src/machine_ram.v` at 1.023 MHz and in turbo alike. Aux RAM `$0000-$BFFF` stays in DDR3 and still holds PHI2 in turbo until its byte arrives.

---

## 128 MB DDR3 Memory Map (`ddr3_port.v`)

Silicon divides the 128 MB DDR3 memory space into four functional regions (addresses are 16-bit word addresses):

| Region | Address Range | Size | Description |
| :--- | :--- | :--- | :--- |
| **Region 0** | `0x0000_0000` – `0x0001_FFFF` | **128 KB** | **Auxiliary display windows**: only `$0400-$0BFF` at `0x0000_0400`-`0x0000_0BFF` and `$2000-$5FFF` at `0x0000_2000`-`0x0000_5FFF`, one byte per 16-bit word (the video reads them through the 40-byte line buffer). All other aux low RAM and both language-card banks are in U11 (`machine_ram.v`, bank 0). |
| **Region 1** | `0x0040_0000` – `0x007F_FFFF` | **4 MB** | **Disk II Images**: Each drive's whole WOZ file, byte for byte. Loaded at mount via SPI `0x30`. |
| **Region 3** | `0x00C0_0000` – `0x00FF_FFFF` | **4 MB** | **DDR3 Self-Test Workspace**: Diagnostic read/write verification area at power-up. After it, the **boot splash framebuffer** (720 x 480 bytes, line y at `0x00C0_0000 + y * 512`), written through the HD port with flag `0x04` and shown by `fb_video.v` while the CPU is held (PRD decision 45). |
| **RAMWorks** | `0x0100_0000` – `0x010F_FFFF` | **1 MB** | **16 × 64 KB aux banks** (one byte per 16-bit word), selected by `$C073`. Bank 0 is the video bank and stays in Region 0 (U11/DDR3 windows); banks 1-15 are CPU-only. |
| **Region 4** | `0x0200_0000` – `0x03FF_FFFF` | **64 MB** | **ProDOS Hard Disk Volumes**: Unit 1 (`0x0200_0000`) and Unit 2 (`0x0300_0000`), up to 32 MB each. Blocks are streamed on-demand via SPI `0x38`. |

---

## Peripheral Subsystems

### 1. Slot 6: Disk II Floppy Controller
- `disk2_card.v` is the card: the `$C0E0`–`$C0EF` switches, stepper, motor, the sequencer's shift register and data latch.
- **Speed & bit-cell timing:** one bit cell is **4 CPU cycles** (`step`, ~3.92 µs at 1.0205 MHz = 255,121 bits/s), so rotational speed is set by the WOZ track's `t_bits` (`(255,121 / t_bits) × 60` RPM; **51,024 bits** = **300 RPM**, whereas 50,000 bits = ~306 RPM and wraps during 16-sector formats).
- `disk2_store.v` plays the track under the head from the WOZ file in DDR3, keeping the word under the head and the next one in hand, so there is no track buffer. Nothing in the FPGA knows what a sector is.
- **Writes** go to DDR3 and flag the drive dirty; Copper reads the file back (SPI `0x39`) and saves the blocks that differ (PRD 10.1).

### 2. Slot 7: ProDOS Hard Disk Block Device
- ROM at `$C700`–`$C7FF` and `$C800`–`$CFFF`: a block driver and a SmartPort (`src/prodos_hd_rom.s`).
- A READ asks Copper over telemetry; Copper streams the block into DDR3 Region 4 (SPI `0x38`), and the CPU copies it out through `$C0F0`.
- **Writes** are write-through: the driver waits while Copper saves the block (PRD 10.2).

### 3. Slot 5: Z-80 CP/M SoftCard
- `z80_softcard.v` is the Apple II SoftCard: `src/t80/` is the vendored TV80 core
  (Guy Hutchison's Verilog port of Daniel Wallner's T80, MIT), and the module
  around it is the address translation and the CPU switch (PRD 09, decision 31).
- **The switch is memory, not a port.** A 6502 **store** to exactly `$C500`
  starts the Z80 — the first one after reset at Z80 `$0000`, later ones resuming
  where it stopped — and the 6502 resumes at `pc + 3`. Any Z80 **memory** access
  that translates to `$C500` hands the bus back, and that access is swallowed: it
  never becomes an Apple cycle. A 6502 read does nothing. The exact byte is a
  recorded deviation (decision 32).
- **The map** is `$0000-$AFFF`→`$1000-$BFFF`, `$B000-$DFFF`→`$D000-$FFFF`,
  `$E000-$EFFF`→`$C000-$CFFF`, `$F000-$FFFF`→`$0000-$0FFF`. The I/O window is
  `$E000`, not `$C000`: CP/M's BDOS and BIOS live at the top of memory.
- **It is not a bus master of anything.** Every Z80 access is translated and
  injected into `a2_bus`'s existing cycle machinery (`z80_master` muxes `a_in`,
  `rwb` and `d_in`), so soft switches, slots, DDR3 wait states and the video
  shadow serve the Z80 exactly as they serve the 6502. While it owns the bus,
  `phi2` is held low — the static 65C02 just stops — and `q2e.v` holds `BE` low. `RDY` must stay high: see PRD 9.3.
- **Timing.** The Z80 runs at `clk_bus`/56 = 2.045 MHz (two T-states per
  1.023 MHz Apple cycle). Its injected cycles always use the 1.023 MHz cycle
  shape whatever the machine speed is, as a safe choice: whether any disk
  timing depends on the Z80 is unverified (decision 32). Turbo is not plumbed
  yet (`q2e.v` ties `speed` to 0).
- **Tests.** `tb_t80_smoke` (the core), `tb_softcard_handoff` (the switch and all
  four window edges at the Apple bus), `tb_softcard_boot` (the whole machine: the
  //e ROM boots a CP/M 2.2 disk from slot 6, the disk's own loader hands over, and
  CP/M reaches `A>`). The boot bench needs a disk:

  ```
  node tools/gen_softcard_floppy.mjs            # Machine/Disks/CPM1.PO -> build/softcard_floppy.hex
  python sim/run_sim.py tb_softcard_boot        # ~30 min: it is a whole CP/M boot
  ```

  `gen_softcard_floppy.mjs` converts with `toWoz()` from `Code/Web/src/woz.js` —
  the same call the board makes on an upload — so the bench boots the bytes the
  hardware would boot. The bench runs the 6502 at `+speed=2` to keep the loader
  short; the Z80's own cycles stay at 1.023 MHz regardless, as above.

  The same run also writes `build/CPM1.woz`, which is what the board needs
  (slot 6's mount streams a WOZ). **On the board this is the acceptance test**
  and it takes seconds, where the bench takes hours:

  ```
  python Tools/upload_disk_file.py "build/CPM1.woz" "/sdcard/Disks/CPM1.woz" COM49 1000000
  # console (115200): unmount s7d1   -- CP/M boot requires no hard disk mounted
  #                   mount s6d1 CPM1.woz
  #                   then Ctrl-Reset
  ```

  The //e autostarts from slot 6, the disk's own 6502 loader finds the card by
  writing $C500, hands over, and CP/M 2.2 prints its banner and `A>`. Flash the
  image (`fpga_sram_load.py --flash`) rather than loading SRAM: a q2e SRAM image
  holds the CPU in reset until the firmware's boot sequence, which is not a real
  boot.

  Use CP/M 2.23 (`CPM223MS.dsk`) for normal work and `CPM1` as the regression disk
  (decision 32). To convert another disk, pass its path to `gen_softcard_floppy.mjs`.

### 4. RAM Capture (`0x40`)
Copper reads 32 bytes per request through telemetry bytes 16..47: main RAM from the video's BSRAM port, aux from the display's line buffer between frames (telemetry byte 13 says when it has arrived). The CPU is not halted. The block RAM holds only the two display windows (`$0400-$0BFF`, `$2000-$5FFF`); a capture of a CPU-only range or the language card reads 0, because the FPGA cannot reach U11 while the CPU owns its address pins.

### 5. Slot 4 / Slot 2: Apple II Mouse Interface Card (`mouse_card.v`)
- Emulates the official Apple II Mouse Interface Card (Model A22-0015 / P/N 670-0030 / 820-0104-B) with Motorola 68705 MCU and 6520 PIA.
- **I/O Registers (`$C0s0`–`$C0s3` and 4-byte mirrors):**
  - `$C0s0`: DDRA / Port A Data (Command and reply byte data bus)
  - `$C0s1`: Control Register A (CRA)
  - `$C0s2`: DDRB / Port B Data (ROM bank select `[3:1]`, handshakes `[7:4]`)
  - `$C0s3`: Control Register B (CRB)
- **Banked ROM (`$Cs00`–`$CsFF`):** 256-byte window into authentic 2 KB 342-0270-C ROM, banked via Port B bits 1..3 (`(Port B[3:1] << 8) | A[7:0]`).
- **Standard Firmware API:** Vectors at `$Cs12`–`$Cs19` (`SETMOUSE`, `SERVEMOUSE`, `READMOUSE`, `CLEARMOUSE`, `POSMOUSE`, `CLAMPMOUSE`, `HOMEMOUSE`, `INITMOUSE`).
- **Input Stream:** Mouse movement deltas and button presses arrive from Copper over SPI as `0xFF 0x05 <buttons> <dx> <dy>`. Pipelined coordinate update logic clamps positions within active boundaries (default $0..1023) and triggers slot `/IRQ` when configured in interrupt mode.
- **Verification:** Unit tested in `sim/tb_mouse_card.v`.

### 6. Slot 7: 1983 Apple //e Diagnostic Card (`diag_card.v`)
- Implements the 1983 Apple //e Diagnostic Card hardware test harness in Slot 7 (used in the `diagnostic` machine profile).
- Overlays test ROM into `$C700`–`$C7FF` and `$C800`–`$CFFF` for comprehensive motherboard diagnostics, memory testing, and self-test execution.

### 7. Modular Backplane Interconnect (`a2_slots.v`) & Profiles
- Encapsulates all expansion slot decoding, multiplexing, and card instantiation.
- Governed at build time by `src/q2e_cards_cfg.vh` generated from machine profiles in `Machine/Profiles/<name>.json` via `Tools/apply_profile.py`.
- Computes telemetry active cards bitmask `Q2E_ACTIVE_CARDS_MASK` returned to Copper in telemetry byte 5.

### 8. Dynamic ROM Staging Port (`Q2E_CMD_ROM_STAGING`, `0x47`)
- DPRAM write ports in `q2e.v` allow Copper to dynamically stage system and peripheral ROMs into FPGA block RAM before releasing the CPU from reset.
- Staged ROM targets: `0x00` System ROM ($C000–$FFFF, 16 KB), `0x01` Character Font ROM (4 KB), `0x02` Disk II Boot ROM (256 B), `0x03` SSC ROM (2 KB), `0x04` Mouse Card ROM (2 KB).

---

## Supported Video Modes (HDMI 720×480p60)

Silicon accurately renders all 6 standard Apple //e video modes:

1. **Text 40-Column**: 40×24 characters using authentic Apple //e font ROM.
2. **Text 80-Column**: 80×24 characters using interleaved Main and Aux BRAM pages.
3. **Lo-Res Graphics**: 40×48 blocks in 16 colors (or 40×40 with 4 lines of text).
4. **Hi-Res Graphics**: 280×192 pixels in 6 colors (Black, White, Green, Violet, Orange, Blue) with color-burst fringe generation.
5. **Double Hi-Res Graphics**: 560×192 pixels in 16 colors, driven by 80-column Aux memory.
6. **Mixed Mode**: Top graphics display with bottom 4 lines of 40/80-column text.

---

## No-Slot Clock (Dallas DS1216 / DS1315)

[`src/nsc_clock.v`](src/nsc_clock.v) emulates the SmartWatch that sits under the
motherboard ROM, the board's only clock (PRD 08). ProDOS 8 has no driver for it
built in: a boot disk needs `NS.CLOCK.SYSTEM` (or `CLOCK.SYSTEM`) from the
prodos-drivers project, which installs one at boot. Without it, files get no date.

- **Knock**: as the datasheet's ROM mode, A2 high reads and A2 low writes the bit
  on A0. 64 writes matching `C5 3A A3 5C C5 3A A3 5C`, LSB first, in `$C100-$DFFF`.
  A read aborts and resets the pointer; a wrong bit stops it until a read. A RAM
  or slot-ROM cycle is simply not counted.
- **Transfer**: the next 64 cycles read one BCD bit on `D0` or write one on `A0`,
  the other seven data bits still from the ROM: hundredths, seconds, minutes,
  hours, day of week, day of month, month, year.
- **The time**: a copy of Copper's virtual clock, which the DS3231 leads. A time
  the //e sets goes back to Copper through telemetry (PRD 8.5). The FPGA counts
  only hundredths.

Tests: `sim/tb_nsc_clock.v` (state machine, sync) and `sim/tb_nsc_bus.v` (the same
through the real `a2_bus` decode and `d_out` path, plus writes).

---

## Asynchronous clock crossings

Four clock domains meet in `q2e` (`clk_bus` 114.5 MHz, `clk_pixel` 27 MHz,
`clk_tmds` 135 MHz, and the DDR3 IP's own). `q2e.sdc` declares them unrelated, so
no timing analysis covers anything that crosses. Single-bit events cross as a
toggle through a three-flop chain (`fill_t`, `req_t`, `ack_t`, `cap_req_toggle`,
`cap_done_toggle`, `aud_tgl`), and the soft switches through two flops. These are the
crossings with **no synchroniser**, why each is safe, and what a change there would
break. Adding one is not automatically the fix:

| Crossing | What makes it safe |
| :--- | :--- |
| `a2_bus` `float_q`: `vdata` (`clk_pixel`) sampled on `clk_bus` | The value is the floating bus, which has no defined value by definition; a torn sample can only produce another meaningless byte. A synchroniser would add 9 ns of latency to a value the CPU samples once per PHI2, and change what floating-bus software sees. |
| `ddr3_port` line buffer: written on the DDR3 IP clock, read on `clk_pixel` | Dual-clock distributed RAM, safe because the write (during `OP_FILL`) and the read are scheduled into disjoint windows: `q2e.v`'s `cap_window` and `video_generator`'s blanking. A fill that overlaps a read of the same line corrupts the picture. |
| `a2_bus` `cap_buf`: written on `clk_pixel`, read on `clk_bus` by the telemetry mux | Copper reads it only after the capture has finished: main RAM after a frame's delay, aux after telemetry byte 13 matches. |
| `q2e` `mix_l`/`mix_r`: `clk_bus` registers sampled on `clk_pixel` | `aud_tgl` is the pixel domain's own request; the bus side cannot update the mix until 2–3 bus clocks after it, so the value is settled long before it is sampled (~20 µs of margin). `audio_mix` uses a proper three-flop chain on `aud_tgl` in the other direction, which is the only edge that needs one. |

## Simulation

`python sim/run_sim.py [tb_name ...]` builds and runs the testbenches with
Icarus Verilog (found on `PATH`, or set `IVERILOG` / `VVP`; no other setup).
It prints a PASS/FAIL/SKIP summary and exits non-zero on a failure.

Two kinds of testbench need inputs that are deliberately not in the repository:

- those that instantiate `a2_bus` (`tb_boot`, `tb_keyboard`, `tb_prodos_hd`,
  `tb_mockingboard`, `tb_nsc_bus`, `tb_clk_card`, `tb_softcard_boot`) read the
  Apple ROM from `roms/apple2e_rom.hex`;
- `tb_disk2` reads a floppy image in `build/`. Run
  `node tools/gen_sim_floppy.mjs` once to make it — it synthesises a
  deterministic disk from `Code/Web/src/woz.js`, so nothing copyrighted or
  external is needed.
- `tb_softcard_boot` reads `build/softcard_floppy.hex`, a real CP/M 2.2 disk
  made by `node tools/gen_softcard_floppy.mjs` from `Machine/Disks/CPM1.PO`.
  It is a whole CP/M boot (~30 min), so it is **skipped unless named**.

When the ROMs are absent the runner reports **SKIP** rather than loading `x` and
reporting PASS on nothing. See [`roms/README.md`](roms/README.md) for how to
supply the dumps.

Coverage is uneven and worth knowing before trusting a green run: the No-Slot
Clock, the input parser, the Disk II store, the SPI frame
master, the TMDS encoder, `prodos_hd`, the CPU self-tests and `video_generator`'s video settings
(`tb_video_cfg`, text only), `ddr3_port` (`tb_ddr3_port`: fills, client priority, the HD and
framebuffer regions) and the splash framebuffer's pixel path (`tb_fb_video`) have benches. The rest of
`video_generator`, the HDMI packet/island chain and the `disk2_store` bulk-upload port
have none, and the `q2e` top has no bench at all — it is only elaborated.

## Build & Synthesis Workflow

Synthesis and Place & Route require **Gowin EDA V1.9.11.03** or **V1.9.12.04**.

### 1. Project Configuration
- Project File: [`Code/RTL/FPGA.gprj`](FPGA.gprj)
- Top-Level Module: [`src/q2e.v`](src/q2e.v)
- Physical Constraints: [`src/q2e.cst`](src/q2e.cst)
- Timing Constraints: [`src/q2e.sdc`](src/q2e.sdc)

### 2. Build
`powershell -File Code/RTL/tools/build.ps1` runs synthesis and place & route and removes
the bitstream if timing fails. Output: `Code/RTL/impl/pnr/q2e.fs`. `FPGA.gprj` opens the same
sources in the Gowin GUI; its file list duplicates `tools/build_q2e.tcl`.

### 3. Programming the FPGA
Which image for which job, and how to load it: `Documents/Guides/PROGRAMMING.md` section 1.1.
