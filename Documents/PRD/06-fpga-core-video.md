# 6. Gateware: Budget, Memory, Apple //e Core, Video

> Part of the Q2e PRD, see [index](00-index.md).

## 6.1 FPGA Resource Budget & Silicon Utilization (LUTs, BRAMs, DSP Multipliers)
GW2A-18 has 46 BSRAM blocks (828 Kb); this assumes about 2 KB usable per block at 8-bit width.

| Use | Size | Blocks |
|---|---|---|
| Disk II image store (in DDR3, not BSRAM) | 233 KB | 0 |
| System ROM (16 KB), character ROM (4 KB), slot ROMs (~5 KB) | ~25 KB | 13 |
| ProDOS staging buffer | 512 B | 1 |
| Video aux line buffers (40 bytes, distributed RAM) | 80 B | 0 |
| Audio and SPI FIFOs | ~2 KB | 1 |
| DDR3 async FIFOs: video fill, SPI pages, read return | ~8 KB | ~4 |
| **Total** | | **see the measured line** |

**Measured instead (2026-11-11, release image `q2e`, `impl/pnr/q2e.rpt.txt`):** BSRAM **41 of 46 (90%)**, 5 free; logic **65 %**; DSP **10.75 of 24**. The table above is the original plan and does not attribute the present blocks; use the report for capacity. The splash framebuffer's line buffer and palette take 2 blocks (decision 45); the developer image adds the debugger's trace ring (decision 38).

If the DDR3 controller FIFOs need more BRAM than planned, 16 KB cache pages would halve any tag storage at the cost of longer SD fetch latency on misses; Rev 1 uses two 32 MB volumes and keeps no tag array in BSRAM. System and character ROMs are verified against standard Enhanced //e binary dumps ($C100–$FFFF and 2716/2732 font ROMs).

Moving aux RAM, disk caches and ProDOS volumes to the module's 128 MB DDR3 frees block RAM. Time-critical paths that the 65C02 CPU reads synchronously on the active bus (the display windows, active system ROM and the ProDOS staging buffer) stay in block RAM to guarantee zero-wait-state determinism independent of DDR3 refresh or arbitration jitter (decision 35).

### 6.1.1 LUT Budget (rough guess, not measured)

The first synthesis and place-and-route have run; the measured result is 60 % logic and 42/46 BSRAM (`impl/pnr/q2e.rpt.txt`, 2026-11-08). The table below is the original estimate and is kept as design intent, not as capacity data. The assumptions built in: an **open-source DDR3 controller**, **HDMI with 48 kHz audio plus video**, and a **video line buffer** (there is no DDR3 frame buffer; 6.4).

| Block | LUT4 estimate |
|---|---|
| Apple //e glue: MMU, IOU, soft switches, language card, slot decode, floating bus | 1.0-1.6 K |
| Bus interface: address decode, data-bus mux, ROM/BRAM read path, CPU clock and reset | 0.7-1.1 K |
| Video generator: text, lo-res, hi-res, double hi-res, character generator, NTSC artifact decode | 1.5-2.5 K |
| Scaler, line buffers, scanline effect, palette | 0.5-1.0 K |
| HDMI video plus 48 kHz audio (data-island packets, audio clock regeneration, TMDS encoders) | 1.0-2.0 K |
| Audio Engine: Speaker toggles + Soft Mockingboard (dual 6522 VIAs + dual AY-3-8910 PSGs + 48 kHz stereo mixer) | 1.6-2.2 K |
| Soft Mockingboard speech: two SSI-263 chips + Votrax SC-01 (7.2.0) | 0.8-1.5 K |
| Disk II slot 6 (DDR3 bit-stream store, state machine, stepper tracking) | 0.5-1.0 K |
| ProDOS slot 7 (block device, SmartPort, ROM window, cache tags) + Dallas DS1216 No-Slot Clock in ROM | 0.5-0.8 K |
| 6551 ACIA and FIFOs (slot 1) | 0.5-0.8 K |
| SPI master, command decoder, channel mux, handshake | 0.5-1.0 K |
| Open-source DDR3 controller for this module (nand2mario, 1,377 logic elements reported) | 1.4-1.8 K |
| DDR3 aux RAM, cache logic and video fetch | 0.8-1.5 K |
| Microsoft Z-80 CP/M SoftCard (T80s core + address scrambler, Slot 5) | 1.3-1.6 K |
| Carbon Wing link (serial, key and button merge, hold and forward) | 0.1-0.15 K |
| Status, debug, buttons | 0.2-0.3 K |
| Capture support: read-override slots, soft-switch readback, clock stop (FR7) | 0.2-0.4 K |
| **Total** | **12.8-20.8 K of 20.7 K (about 62%-100%)** |

**DDR3 controller basis.** A controller for exactly this module already exists: [nand2mario/ddr3-tang-primer-20k](https://github.com/nand2mario/ddr3-tang-primer-20k) (the author is the one behind NESTang and SNESTang), a DDR3 controller for the Tang Primer 20K (GW2A-18C) under the **Apache-2.0** licence.
- **What it reports:** DDR3-800, about 90 ns read latency, **1,377 logic elements (6% of the GW2A-18C)**, built on the Gowin `OSER8_MEM` and DQS primitives, with ZQ calibration, write leveling, read calibration and dynamic ODT. The interface is **one 16-bit word per command with no bursting**.
- **Status:** the upstream repository is dormant (5 commits, last update September 2022, no releases). The fork [mobilinkd/ddr3-tang-primer-20k](https://github.com/mobilinkd/ddr3-tang-primer-20k) is active (63 commits). It measures 159 MB/s of sustained reads on the upstream design, which is command-rate limited, and aims for 400 MB/s. The fork adds an `accept` pulse and uses a lower-level `rd`/`wr`/`refresh`/`busy` port instead of the vendor application port, so code is not interchangeable between the two.
- **Other candidates** ([core_ddr3_controller](https://github.com/ultraembedded/core_ddr3_controller), about 9% of an Artix-7 XC7A35T, and [AngeloJacobo/ddr3-controller](https://github.com/AngeloJacobo/ddr3-controller)) target Xilinx and Lattice, not Gowin.
- **The module's DRAM:** the Tang Primer 20K core module carries the same GW2A-18C and 1 Gbit DDR3 that this controller was written for, so no new PHY is needed. Whether it works unchanged on this design is checked by the Milestone 2 memory test.

- **Work item and risk:** integrate and verify, not port. Check the licence notices (Apache-2.0 needs the licence text kept), pick the upstream or the fork, run a memory test on this module, and check the clock plan: DDR3-800 needs its own fast-clock PLL on top of the 114.5 MHz bus clock and the HDMI clocks (three of the four PLLs, 2.2.4). The fallback is still the Gowin DDR3 IP, estimated at 2.5-4.0 K LUTs, which would raise the total to about 12.3-20.9 K (59%-101%).
- **Bandwidth check:** the controller does one command at a time, about 70 ns per 16-bit write and 90 ns per 8-word read, and the worst-case load is about 52% (section 6.2).
- **HDMI basis:** the open-source [hdl-util/hdmi](https://github.com/hdl-util/hdmi) core supports 720x480p with 48 kHz audio through data-island packets. No LUT figure was found for it, so 1.0-2.0 K is a guess from its structure (three TMDS encoders, packet generation, audio clock regeneration, serializers using the device's I/O primitives).
- Not included: the rev2 real-drive Disk II sequencer (about +0.5 K), the rev2 SD core (about +0.3-0.5 K for SPI mode), and Uthernet (CS8900A) emulation. The Z-80 SoftCard is included in the table above.
- **Descoping order if the total lands above about 85%** (each cut needs no hardware change): (0) move the Z-80 SoftCard to the alternate bitstream (9.6); (0a) build without the Carbon Wing link (the Wing then stays unused); (1) cheat read-override slots down to 2, then none (FR7.3); (1a) drop the SSI-263 speech chip (the sound section stays); (2) move Soft Mockingboard to optional gateware build; (3) SmartPort and volumes 3 and 4, leaving the block entry with 2 volumes (FR3.2); (4) the scanline and palette effects. ESP32-only features (WPS, the captive portal, capture BMP and dump files) use no FPGA resources, so they are outside this budget.
- Hard multipliers: the build uses 8.75 DSP blocks of 24 (mixer averaging plus the video mono/scanline stages). The mixer gains are fixed; there is no volume attenuation in Rev 1 (7.3).


---

## 6.2 Memory Architecture, DDR3 Controller & High-Throughput Memory Arbiters

Checked against the reference controller ([nand2mario/ddr3-tang-primer-20k](https://github.com/nand2mario/ddr3-tang-primer-20k), source files `ddr3_controller.v`, `ddr3_top.v`, `tang20k.cst`), the SK Hynix H5TQ1G63EFR datasheet, and the Sipeed Tang Primer 20K SOM schematic in `Documents/Datasheets`. Controller specifications are validated during Milestone 2 memory testing.

**Hardware match**
- **Chip:** the controller was tested on the same SK Hynix H5TQ1G63EFR (1 Gbit, x16, 128 MB) as the module. The datasheet lists 800 MT/s at CL6, standard DLL-on operation, 0-85 degrees C (commercial) and a 7.8 us refresh interval up to 85 degrees C.
- **Pins:** all 48 DDR3 balls in the reference constraint file (address, bank, data, strobes, masks, clock, control) appear in the SOM schematic and are not on the SO-DIMM connector, so none collide with the mainboard pin plan (4.1.2). The data pins sit in 1.5 V SSTL15 banks with internal VREF.
- **Clock source:** the same 27 MHz oscillator (ball H11) that the HDMI clock uses.

**Clocks and placement** (2.2.4): one PLL from the 27 MHz oscillator gives fclk 398.25 MHz, a 90 degree shifted `ck` and pclk 99.56 MHz (fclk / 4), pinned in the reference design at `PLL_L[0]` with a DLL. The 400 MHz output limit of the -8/-7 grades is just above 398.25 MHz.

**Behaviour that shapes the design**
- **Reads:** one command returns 8 consecutive 16-bit words (128 bits) after 9 pclk cycles (about 90 ns).
- **Writes:** one command writes one 16-bit word (a BC4 burst with data masks chosen from `addr[1:0]`) and takes 7 pclk cycles (about 70 ns). There is no byte-mask input, so a single byte cannot be written without a read-modify-write.
- **One command at a time:** the next command can start when `busy` clears. Every access activates its row and precharges automatically, so there is no row-hit advantage and no penalty for scattered addresses.
- **Refresh is the user's job:** pulse `refresh` about every 7.8 us (781 pclk cycles); each takes 20 cycles (about 200 ns), roughly 2.6% of the time.
- **Initialisation:** 200 us reset wait, 500 us clock-enable wait, mode registers, ZQ calibration, write leveling and read calibration, about 1-2 ms in all. Calibration runs once; the reference design shows no periodic recalibration.
- **Address:** 26-bit word address (13 row, 10 column, 3 bank bits), 64 M words = 128 MB.

**Data layout & Memory Map (decided from the above)**
- **CPU RAM:** the Rev 1 build keeps the CPU-only main ranges and the language card (both banks) in the external SRAM, and the two main display windows in block RAM. Only the two aux display windows (`$0400-$0BFF` at `0x00400`-`0x00BFF` and `$2000-$5FFF` at `0x02000`-`0x05FFF`) occupy DDR3, one byte per 16-bit word, because the video reads them through the 40-byte line buffer; the rest of aux low RAM and both language-card banks are in U11 (decision 35). There is no shadow of main RAM (6.3).
- **Everything else is packed two bytes per word:** floppy images and ProDOS blocks arrive in whole blocks, so packing costs nothing.
- **DDR3 Base Address Map (128 MB / 64 M Words, 26-bit Word Address):**

| Base | Word address range | Contents |
|---|---|---|
| `0x0000_0000` | `0x0000_0000` - `0x0001_FFFF` | CPU RAM in DDR3: only the two aux display windows (`$0400-$0BFF` at `0x0000_0400`-`0x0000_0BFF`, `$2000-$5FFF` at `0x0000_2000`-`0x0000_5FFF`), one byte per 16-bit word (the video reads them). The rest of aux low RAM and both language-card banks are in U11. |
| `0x0040_0000` | `0x0040_0000` - `0x007F_FFFF` | Floppy images, drives 1 and 2 (`Q2E_CMD_WOZ_CHUNK`) |
| `0x00C0_0000` | `0x00C0_0000` - `0x00FF_FFFF` | Self-test scratch at power-up; then the boot splash framebuffer, 720 x 480 bytes, line y at `0x00C0_0000 + y * 512` (decision 45) |
| `0x0100_0000` | `0x0100_0000` - `0x010F_FFFF` | RAMWorks: 16 × 64 KB aux banks, one byte per word (bank 0 is the video bank and lives in Region 0; banks 1-15 are CPU-only) |
| `0x0200_0000` | `0x0200_0000` - `0x03FF_FFFF` | ProDOS HD, two 32 MB volumes (`Q2E_CMD_HD_CHUNK`) |

The gaps are unused. Addresses are the ones formed in `ddr3_port.v`; there is no ROM-copy or shadow region, and the only frame buffer is the boot splash's, in Region 3.

**RAMWorks (16 MB, runtime selectable 64 KB–16 MB via SPI `0x4A`):** the `$C073` bank latch (mirrors `$C071`/`$C075`/`$C077`, data byte = bank) selects one of up to 256 aux 64 KB banks (masked to the configured size). Bank 0 is the existing aux bank and always feeds the video; banks 1–255 are CPU-only DDR3 at `0x0100_0000 + bank × 0x1_0000 + physical`, including the aux language card. The latch is zero at power-up and is **not** cleared by RESET, as on the AE card; writing it also strobes the paddles through the IOU.

**Load against the controller** (about 70 ns per write, about 90 ns per read, one at a time): video line fill (40 bytes per line during blanking), CPU aux accesses, floppy upload/readback and ProDOS block streaming share the arbiter. The original worst-case estimate of 52 % assumed a 54 KB frame buffer and a CPU write snoop, neither of which Rev 1 has; it is an upper bound, not a measurement. The floppy track copy (6,656 bytes = 416 reads) takes about 37 us. There is no 128 KB dump path in Rev 1 (15.5).

**Integration rules**
- **One arbiter** feeds the controller; priority is video line fill, then the CPU, then floppy, then ProDOS (`ddr3_port.v`).
- **Coherence:** one command is outstanding at a time, so a read cannot overtake an earlier write to the same word.
- **Never block the CPU:** the CPU runs from the SRAM and block RAM, so DDR3 stalls cannot slow it.
- **Watchdog:** a command that does not complete in ~4 us is aborted, PHI2 is released and the fault bit in `diag` is set. A stalled IP must not hold the bus forever.
- **Block reads:** the disk readback uses one BL8 burst per 8 words instead of one command per word; the address must be 8-word aligned.

**Toolchain and licence**
- The reference design was built with Gowin EDA 1.8.0.7 using SystemVerilog and the "use dual-purpose pins as regular I/O" option. This project uses 1.9.12.04; if the primitives (`OSER8_MEM`, `IDES8_MEM`, `DQS`, `DLL`) behave differently, build with 1.8.0.7 side by side.
- The reference repository has an iverilog and GTKWave simulation setup, so the arbiter can be simulated against a DDR3 model before hardware.
- Apache-2.0: keep the licence text and notices. The upstream repository is dormant (September 2022); the `mobilinkd` fork is active but uses a different user port.

**Remaining checks** (all in the Milestone 2 DDR3 spike): the memory test with a random single-word write pattern, the 1.9.12.04 build, calibration repeatability across power cycles and temperature, and the real clock and PLL results (open item O1).


---

## 6.3 Apple //e Core Logic: MMU, IOU, Soft Switches, Language Card & Auxiliary RAM

- **FR1.1 CPU**: External WDC 65C02 chip (no soft core in the FPGA). A 14.31818 MHz NTSC master clock from the mainboard's clock generator (§2.2.4) feeds a PLL-capable FPGA pin. Silicon derives the CPU clock from it, including the Apple's stretched 65th cycle, for an average of 1.0227 MHz. The HDMI 27 MHz pixel clock comes from the Tang module's own on-board oscillator, and HDMI audio needs no extra clock (§2.2.4, FR2.3). The CPU automatically drops to 1.023 MHz while the Disk II motor is on and for 1 s afterwards, so disk timing loops keep working (the web UI can disable this). Turbo is a **setting, not a key** (there is no turbo button and the OSD menu that was to carry it is a non-goal, 19.2 item 10): the Web UI's *CPU Speed* dialog and the console's `turbo` command write SPI `0x49`, and the gateware holds the rate in `a2_bus.v`. The steps divide the master (3.58 MHz = 14.318 ÷4 and 7.16 MHz = 14.318 ÷2, matching the TransWarp, Titan and TransWarp II accelerators); the chosen rate is taken at a cycle boundary, never mid-phase, and slot/`$C0xx` cycles stay at the 1.023 MHz Apple shape whatever it says. An 8.18 MHz step (÷1.75) would exceed the 8 MHz rating. The rate is saved in NVS and re-sent until the FPGA echoes it, so it survives a bitstream reload. Rev1 runs the whole board at 3.3 V (no level shifters), where the W65C02S is rated for 8 MHz, so 8 MHz is the turbo ceiling. (The earlier "F11 key / hold ESC at boot" plan is withdrawn with the OSD: Rev 1 firmware decodes neither.)
- **FR1.2 Memory** (the FPGA is the only master of the DDR3; Copper accesses it only through the FPGA over SPI):
  - 64 KB Main RAM + 64 KB Auxiliary RAM (128 KB total), in one external 128K×8 3.3 V SRAM chip on the 65C02 bus; the FPGA drives A16 (main/aux bank select). Rev 1 splits the access: the two display windows and the CPU-only main ranges are served from block RAM and the SRAM at bus speed, and the aux display windows are in DDR3 while the rest of aux low RAM and the aux language card are in U11 (decision 35). There is no full DDR3 shadow of main RAM; Copper reads RAM for debug and capture through the FPGA's capture path (15.5).
  - System ROM is held in FPGA BRAM and loaded by Copper over SPI at boot from the ESP32 flash or the SD card `/rom` folder (SD card takes priority if both exist). If no ROM is found, Copper reports it in the Web UI and the UART console, and the system halts; the CPU is held in reset until DDR3 calibration, the ROM load and the re-mounting of the saved disks (FR3.5) complete. Copies of ROM images are also stored in DDR3 so ROM sets can be switched without rereading the SD card, but the active ROM is served from BRAM because CPU reads must meet bus timing (DDR3 latency is too variable).
  - Language card bank-switching ($D000–$FFFF, Bank 1 and Bank 2). Physical placement follows the //e MMU: the FPGA drives SRAM address bit 12 as `SRAM_A12 = A12 xor (Dxxx and BANK1)` (the MMU's `MA12`), so Bank 2 lives at physical `$D000`–`$DFFF` and Bank 1 at physical `$C000`–`$CFFF`, in main and aux (2.2.1.4). `BANK1` is set by `$C088`–`$C08F` and cleared by `$C080`–`$C087`. The write-enable needs two consecutive reads of an odd `$C08x` switch (a write in between resets it), and while the card is write-protected, `$D000`–`$FFFF` writes never reach the SRAM (`SRAM_CE#` held high, 2.2.2.4). The SRAM sees the physical address, `SRAM_A12` and the bank bit A16 included (main bank `0x10000`+, aux bank `0x00000`+).
  - Aux RAM soft-switches (`RAMRD`, `RAMWRT`, `80STORE`, `PAGE2`, `HIRES`).
  - **Rev 1 as built (2026-11-07, decision 35):** with `U11` fitted, the language card and the CPU-only main ranges (`$0000-$03FF`, `$0C00-$1FFF`, `$6000-$BFFF`) are served by the SRAM at bus speed (no PHI2 hold, no turbo penalty), and the two display windows (`$0400-$0BFF`, `$2000-$5FFF`) are the only main RAM in block RAM, where the video reads them. Aux display windows remain in DDR3 because the video reads them through the line buffer; the rest of aux low RAM and the aux language card are in U11 too. There is no DDR3 shadow of main RAM. The paragraphs above are the target for Rev 2.
- **FR1.3 Slot Bus**: Standard Apple II peripheral slot architecture ($C100–$C7FF I/O select, $C800–$CFFF common expansion space) implemented via the modular slot backplane interconnect (`Code/RTL/src/a2_slots.v`), configured by `src/q2e_cards_cfg.vh` across 5 read-only factory presets (`core`, `cpm`, `diagnostic`, `gaming`, `gui`) plus custom user profiles (`Machine/Profiles/*.json`, managed by `Tools/slot_profile.py`):
  - Slot 1: **Grappler+** printer card (`cpm` and `gui` presets), or the **Super Serial Card (SSC)** ACIA 6551 at `$C098-$C09B` (the ACIA sits at +$8 of the slot's 16 bytes) with DIP switch blocks at +$1/+$2 (`$E1`/`$00`: 9600, SIC/P8, 8N1) and 2 KB ROM, bridged to the ESP32 Wi-Fi virtual modem (FR4.1, Chapter 15).
  - Slot 2: the **Super Serial Card** at `$C0A8-$C0AB` (`cpm` and `gui` presets), Empty (floating bus at `$C200` and `$C0A0`), Thunderclock Plus, Grappler+, or the **Apple II Mouse Interface Card**.
  - Slot 3: Motherboard 80-Column Display & Extended 80-Column Text Card firmware / **RamWorks III 16MB** ($C073 latch, up to 256 banks in DDR3, runtime selectable 64 KB–16 MB).
  - Slot 4: **Soft Mockingboard "C" Sound Card** (Dual 6522 VIAs + Dual AY-3-8910 / YM2149 sound generators + dual SSI-263 speech chips, FR2.3, §7), or official **Apple II Mouse Interface Card** (670-0030, Chapter 11).
  - Slot 5: **Microsoft Z-80 CP/M SoftCard** (T80 core, FR3.6, §9), or relocated Mockingboard C.
  - Slot 6: **Disk II Floppy Controller** (virtual dual-drive controller, FR3.1, §10).
  - Slot 7: **ProDOS Block Storage Controller** (block and SmartPort entries, two 32 MB volumes, FR3.2, §10), or **1983 Apple //e Diagnostic Card** (`diag_card.v`, ROM overlay test harness).
  - **Motherboard Invariants (all profiles):**
    - **RamWorks III 16MB**: Up to 256 × 64 KB banks in DDR3 Region RAMWorks (`0x0100_0000`–`0x01FF_FFFF`) latched via `$C073` (mirrored at `$C071/$C075/$C077`). Power-on zero, bank preserved across resets.
    - **Dallas DS1216 / DS1315 No-Slot Clock (NSC)**: Living transparently in motherboard ROM space ($C100–$DFFF, §8), consuming zero expansion slots and synchronized from Copper's virtual RTC.
- **FR1.4 Input**: Keyboard, gamepad, BLE input, and mouse input come from Copper (the ESP32-S3). The mainboard has no PS/2 or game-port connectors. An optional Rev 2 **Carbon Wing** (5.2.5) adds a real Apple //e matrix keyboard and a game/paddle port, decoded in a CPLD on the Wing.
  - **Rev 1 input path:** the Web UI keyboard/gamepad/mouse and typed input on the serial console reach Copper and are sent as SPI input bytes (12.2). Rev 1 firmware has **no USB HID or BLE HID host**, so Port 2 provides switched 5 V (TPS2051C `U17`) and a fault input only.
  - **Mouse Input Stream:** When the Apple II Mouse Card is populated (Slot 4 or Slot 2), Copper streams mouse deltas and button events to Silicon via dedicated special input packets (`0xFF 0x05 <buttons> <dx> <dy>`). `input_controller.v` routes these to `mouse_card.v` where coordinates are accumulated within active clamps (default $0..1023) and interrupt flags are raised per PIA configuration (Chapter 11).
  - Copper sends key, button and joystick events to Silicon over the SPI control channel (the SPI key bytes, 12.2). Silicon presents them in the Apple //e keyboard registers (`$C000`/`$C010`), the pushbutton inputs (Open/Solid Apple on `$C061`/`$C062`) and emulated paddles (`$C064`–`$C067`, timed by `$C070`).
  - **Paddle timer emulation:** Silicon implements two 12-bit down-counters (paddles 0 and 1) clocked at 1.0227 MHz. When the CPU writes to `$C070`, each paddle counter is loaded with $\text{TimerCount} = \text{AxisByte} \times 11$, spanning 0 to 2,805 cycles ($\approx 2.74\text{ ms}$, precisely matching the authentic $11\mu\text{s} + 0.011 \times R \times C$ analog NE558 multivibrator timing). Reads of `$C064`/`$C065` return bit 7 = `1` while `(TimerCount > 0)` and `0` after expiration.
  - **Carbon Wing sources (5.2.5):** config registers `0x50` (keyboard sources: Wing keyboard, USB/BLE keys), `0x51` (game sources: Wing port, gamepad buttons, and per-axis source) and `0x52` (Wing input capture) choose what feeds the keyboard latch, `PB0-PB2` and the paddles (12.3). While a Wing section is enabled the FPGA does not drive the addresses it owns (`$C000`, `$C010`, `$C061-$C067`) except the D6-D0 floating-bus byte where the Wing drives only D7; keys and buttons from Copper reach the Wing in serial frames (12.4). If the Wing stops answering for 15 ms the FPGA answers those addresses itself again from Copper events.
  - Reset (and Ctrl-Reset) combinations are also decoded by Copper, but the on-board RESET button (FR6.5) goes straight to the FPGA, so it works even if the ESP32 is not running. The Carbon Wing keyboard's Ctrl-Reset pulls `/RES` low and the FPGA resets its soft switches when the Wing reports it.
  - No input is available until Copper has booted. The CPU is held in reset until then anyway (FR1.2).

- **FR1.5 Compatibility behaviours**:
  - **Floating bus:** a read of an unmapped `$C0xx` address returns the byte the Apple video scanner fetched in that cycle, as on a real //e. `src/a2_bus.v` keeps the 65-cycle/262-line scanner (`sc_col` 0-64, `sc_line` 0-261) and forms the text/lo-res or hi-res address for the current mode and page with H = `sc_col & 0x3F`; H 40-63 reads the screen holes/following row and V 192-261 keeps fetching through VBL. The byte is fetched from the main display block RAM on the CPU port during PHI2 low, latched before the CPU read, and driven on D for an unmapped `$C0xx` read. In 80-column/DHGR the **main** byte is on the bus; the aux byte is not. `sim/tb_floating_bus.v` checks text/lo-res/HGR/DHGR, page 1/2, HBlank, VBL, 80-column, `$C019` and the MECC double-read slot check.
  - **Carbon Wing ownership:** on reads of the addresses owned by an enabled Wing section (5.2.5) the FPGA releases the data bus bits the Wing drives and keeps driving the floating-bus byte on the others; it never drives and the Wing never drives the same bit in the same cycle. The FPGA keeps decoding writes to `$C058-$C05F` for its own AN3 (double hi-res) state.
  - **Interrupts:** the FPGA drives `IRQB` (open drain) for slot devices that interrupt, such as the 6551 ACIA in slot 1 and the 6522 VIAs in the Soft Mockingboard (Slot 4). `NMIB` is unused in rev1.
  - **Instruction set:** the CPU is a real W65C02S in the socket, and the FPGA only sees its bus, so every opcode does what that chip does; nothing is emulated or trapped. Per WDC's data sheet:
    - **No undefined opcodes.** Every unused opcode is a NOP of fixed length (1, 2 or 3 bytes) and cycle count, for example `$02` (2 bytes, 2 cycles) and `$5C` (3 bytes, 8 cycles). None hangs the machine.
    - **No NMOS 6502 "illegal" opcodes** (`LAX`, `SAX`, `DCP` and the rest): they are side effects of the NMOS decoder and exist on no 65C02.
    - **Enhanced //e:** matches, except that the W65C02S also executes `RMB`/`SMB` (`$x7`), `BBR`/`BBS` (`$xF`), `WAI` (`$CB`) and `STP` (`$DB`), which the Enhanced //e's 65C02 (NCR, GTE) treats as NOPs. Software that relies on that is rare and is accepted.
    - **Unenhanced //e (the original ROM sets):** that machine had an NMOS 6502, and the board always runs a 65C02. Programs that use NMOS illegal opcodes (some copy protection and demos) fail here, as they do on a real Enhanced //e, which Apple told developers to expect. Choosing an original ROM set changes the ROMs, not the CPU. Cycle counts are the 65C02's too: decimal-mode `ADC`/`SBC` take an extra cycle, and `JMP ($xxFF)` has no page-wrap bug, so NMOS cycle-counted code can drift. Not fixed: it would need an NMOS 6502 in the socket, which the board is not designed for.
  - **Clock (Dallas DS1216 / DS1315 No-Slot Clock)**: The system implements an authentic Dallas Semiconductor DS1216 "Phantom Clock" / No-Slot Clock (NSC) state machine directly in FPGA gateware (§8). Snooping motherboard ROM reads for the standard 64-bit unlock knock pattern (`0xC5, 0x3A, 0xA3, 0x5C, 0xC5, 0x3A, 0xA3, 0x5C`), it unlocks to stream current BCD date and time over data bus bit 0, synchronized over SPI from the ESP32's SNTP network time client. Consumes **zero expansion slots** and is the board's only clock (decision 47). ProDOS 8 has no driver for it built in (no version through 2.4.3): a boot disk needs `NS.CLOCK.SYSTEM` or `CLOCK.SYSTEM` to date files (§8.6).
  - **Reset:** a short press of the RESET button keeps CPU `RESB` asserted until released (warm reset, like Ctrl-Reset). Holding RESET for 2 s initiates a cold reset: the FPGA keeps `RESB` low and informs Copper over SPI (OP_SYS_RESET), which reloads the ROM from storage and re-mounts the disks (FR3.5) before `RESB` is released.


---

### 6.3.1 Address and I/O Map, Slot Ownership

The FPGA decodes every CPU cycle and decides who answers. A slot is owned either by a built-in FPGA card or by a Wing card, from the slot map Copper sends at reset; a Wing-owned slot is unmapped in the FPGA and its cycles go out on `J_EXP_BUS`.

1. **Map:**

| Range | Function | Who answers |
|---|---|---|
| `$0000`–`$BFFF` | main / aux RAM (`RAMRD`, `RAMWRT`, `ALTZP`, 80STORE) | SRAM (2.2.1.4) |
| `$C000`–`$C07F` | keyboard, soft switches, speaker, cassette, game I/O, strobes | FPGA (Carbon Wing supplies keyboard and game-port data, 5.2.5) |
| `$C080`–`$C08F` | language card switches | FPGA |
| `$C090`–`$C0FF` | slot 1–7 device select, 16 bytes each (`$C080 + 16·s`) | built-in card or Wing (`/DEVICE_SELECT` decoded on the Wing) |
| `$C100`–`$C7FF` | slot ROM `$Cs00`–`$CsFF` | built-in card, Wing (`/IO_SELECT` on the Wing) or the internal ROM (item 2) |
| `$C800`–`$CFFE` | shared expansion ROM | the current `$C800` owner (item 3) |
| `$CFFF` | access releases `$C800` ownership | all cards |
| `$D000`–`$FFFF` | ROM or language card RAM | FPGA / SRAM, unless a Wing card pulls `/INH` low |

2. **IIe ROM switches (honoured exactly):**
   - `INTCXROM` (`$C006` off / `$C007` on, read at `$C015`): on maps the internal ROM over all of `$C100`–`$CFFF`; no slot or Wing sees `$Cnxx` or `$C800` cycles, and `EXP_IOSTROBE_N` stays high.
   - `SLOTC3ROM` (`$C00A` internal / `$C00B` slot, read at `$C017`): selects the internal 80-column firmware or slot 3 for `$C300`–`$C3FF`.
   - `INTC8ROM`: set by any access to `$C300`–`$C3FF` while `SLOTC3ROM` selects internal; maps the internal ROM at `$C800`–`$CFFF` until `$CFFF` is accessed.
3. **`$C800` ownership & `EXP_IOSTROBE_N` cycle enable:** the last slot whose `$Cs00`–`$CsFF` page was accessed owns `$C800`–`$CFFF` (tracked by the FPGA as a 3-bit "C8 owner", cleared to none by a `$CFFF` access or reset). The FPGA asserts `EXP_IOSTROBE_N` (active low, SO-DIMM 152, `J_EXP_BUS` B44) during any cycle that a Wing slot card must answer: (a) a `$C800`–`$CFFF` access when the current `$C800` owner is a Wing-mapped slot (`INTCXROM` off, `INTC8ROM` off), or (b) a `$Cs00`–`$CsFF` or `$C080+16·s` access to a slot `s` mapped to a Wing (Rev 2 slot map) (with `INTCXROM` off for `$Cs00`, and `SLOTC3ROM` set to slot for `$C300`). The Gold Wing qualifies its local `/IO_SELECT`, `/DEVICE_SELECT`, slot `/IO_STROBE` (when `A[15:11] == 5'b11001`) and `U_DATA_BUF` `/OE` with `!EXP_IOSTROBE_N` (§5.2.3), preventing a physical card from driving `D0`–`D7` when `INTCXROM` is on or when its slot is assigned to an internal FPGA card.
4. **Contention rules:** for a Wing-owned range the FPGA never drives `D0`–`D7` and keeps the SRAM deselected; the access is stretched and aligned to `EXP_PHI0` (2.2.4.3 item 6). `/INH` (`EXP_INH_N`, SO-DIMM 176, `J_EXP_BUS` B45, FPGA internal pull-up) from a Wing makes the FPGA stop driving ROM or language-card data for `$D000`–`$FFFF`.
5. **Card identification probe:** at reset, with the CPU held in reset and `BE` low, the FPGA uses bus-master mode (decision 3) to read, for each Wing-owned slot `s`, the bytes `$Cs05`, `$Cs07`, `$Cs0B`, `$Cs0C` (Pascal 1.1 firmware ID) and `$CsFB`, `$CsFF` (SmartPort / ProDOS block device), then accesses `$CFFF` to release `$C800`. The bytes go to Copper in `OP_WING_LIST` (12.3); Copper matches them against a known-card table on the SD card (`/config/cards.json`) and the Web UI lists the card name or "Unknown card". Reading the slot ROM is what ProDOS does at boot, so it is safe for cards that follow the Apple firmware rules.

## 6.4 Video Processing Subsystem: Rendering Pipeline, Palettes & Scanlines
- **FR2.1 Video Modes**:
  - 40-column and 80-column text (Primary and Alternate character sets with MouseText).
  - Low-Resolution Graphics (40×48, 16 colors) and Mixed Mode.
  - High-Resolution Graphics (280×192, 6 colors with authentic NTSC artifact decoding).
  - Double High-Resolution Graphics (560×192, 16 colors).
- **FR2.2 Video Output**: HDMI 720×480p at 59.94 Hz with the exact CEA-861 VIC 2 timing (NTSC only, no PAL: decision 10) (858×525 total, 27 MHz pixel clock from the module's oscillator), free-running.
  - The video generator renders Apple //e video directly at the Apple's own raster timing (from the 14.31818 MHz master): display windows are read from block RAM and, for 80-column/double-res, a 40-byte aux line buffer is filled from DDR3 during blanking. HDMI scans the pixel stream out at standard timing with integer 2× scaling (560×384 centred, with borders). **Rev 1 has no DDR3 frame buffer.**
  - The 59.92 Hz (Apple) versus 59.94 Hz (HDMI) difference is absorbed by repeating or dropping one frame about every 55 s.
  - Why this design: HDMI keeps standard timing, so no display has to accept a non-standard mode, and the Apple raster stays authentic (vertical-blank flag `$C019`, floating bus and mid-frame mode changes still work).
  - Later gateware, with no hardware change: full-screen scaling.
  - Palette options (Web UI "HDMI Video", FR5.4): Off (sharp colour), Color TV (composite NTSC artifact emulation), Green (P31), Amber (P134) and White (P4).
  - CRT scanline simulation: Off, 25%, 50% or 75%.
  - **Expansion Bus Analog Video Signals (Planned for Argon Wing / CRT out):** To support native analog composite / RGB generation on an external Wing, the video pipeline must tap and export 6 logic signals to `J_EXP_BUS`:
    - `SERO`: Serialized raw video bitstream from the dot shifter.
    - `14M`: 14.31818 MHz master pixel clock.
    - `HSYNC`: Horizontal synchronization pulse.
    - `VSYNC`: Vertical synchronization pulse.
    - `MODE0`, `MODE1`: 2-bit encoded active display mode (Text / Lo-Res / Hi-Res / Double Hi-Res / 80-Col) for correct color subcarrier decoding and palette mapping.
- **FR2.3 Audio Subsystem & Integrated Soft Mockingboard Synthesizer**:
  - **Motherboard 1-Bit Speaker (`$C030`)**:
    - Cycle-accurate transition capture: An address decode strobe to `$C030` toggles the internal speaker flip-flop state.
    - An analog step-response RC filter model smooths the square transitions into authentic acoustic cone transients, eliminating high-frequency digital harshness and DC offset drift.
    - Panned center: Rendered equally into both Left and Right audio channels.
  - **Integrated Soft Mockingboard Sound Card (Slot 4 / Slot 5)**:
    - Built-in FPGA gateware emulation of the **Sweet Micro Systems Mockingboard "C"** sound card, including its SSI-263 and Votrax SC-01 speech chips (ch. 7).
    - **Dual 6522 VIAs (Versatile Interface Adapters)**:
      - VIA 1 at `$C400`-`$C47F` (Left Channel Control).
      - VIA 2 at `$C480`-`$C4FF` (Right Channel Control).
      - **Hardware Timer 1 & Timer 2 Interrupts**: Fully cycle-accurate timers driving CPU `IRQB`. Enables interrupt-driven background music playback in classic titles (*Ultima IV/V*, *Skyfox*, *One on One*, *The Bard's Tale*, *Music Construction Set*) without slowing down gameplay.
      - 8-bit bidirectional data bus (Port A) and bus direction/control handshake (Port B `BC1`, `BDIR`).
    - **Dual AY-3-8910 / YM2149 Programmable Sound Generators (PSGs)**:
      - Clocked at $1.0227\text{ MHz}$ (Phase 2 CPU clock).
      - **6 Polyphonic Tone Channels** (3 per PSG: Channels A, B, C on Left; Channels D, E, F on Right).
      - **2 Pseudo-Random Noise Generators** (17-bit linear feedback shift registers for explosions, percussion, and snare drums).
      - **2 Multi-Waveform Envelope Generators** (16-bit period down-counters supporting 8 hardware attack/decay/triangle shapes).
      - **Logarithmic DAC Transfer Table**: Authentic non-linear 16-level amplitude curves scaled to 16-bit linear PCM, reproducing genuine analog PSG punch and warmth.
  - **Digital Audio Mixing & Dynamic Limiting**:
    - **Sample Rate**: **48.000 kHz, 16-bit signed stereo L-PCM**.
    - **Stereo Spatial Soundstage**:
      - Left Channel: PSG 1 (Voice A + Voice B + Voice C) + `$C030` Motherboard Speaker.
      - Right Channel: PSG 2 (Voice D + Voice E + Voice F) + `$C030` Motherboard Speaker.
    - **No clipping by construction:** the voice and speaker gains sum to 16 bits at most; speech and drive sound saturate (7.3).
    - **Volume:** fixed gains in Rev 1; the three attenuators are specified in 7.3 and are not wired (decision 36).
  - **HDMI Digital Transport**:
    - Sample strobe generated by exact integer division from 27 MHz HDMI oscillator ($27.000\text{ MHz} / 48\text{ kHz} = 562.5$ clocks, alternating 562 and 563 cycles).
    - Encoded into HDMI Audio Sample Packets (Packet Type `0x02`) across TMDS data islands with Audio Clock Regeneration ($N = 6144, CTS = 27000$) and CEA-861-D Audio InfoFrames.
    - Zero audio drift, phase jitter, or lip-sync latency. (Displays without HDMI audio give no sound).
