# 15. NFRs & Acceptance Tests

> Part of the Q2e PRD, see [index](00-index.md).

## 15.1 Non-Functional Requirements (NFR)

1. **Deterministic Latency**: the bit under the Disk II head must always be available: `disk2_store.v` keeps the current 16-bit word and the next one fetched from DDR3 (a read of a few tens of clocks against ~1,750 clocks per word), with no track buffer and no SPI on the read path. A ProDOS block read must complete in under 10 ms on a cache hit (dominated by the CPU copy at 1 MHz) and under 30 ms on a miss.
2. **Memory Footprint**:
   - Web application single-file bundle size target: `< 100 KB` gzipped. **Not met:** the committed `web_assets.h` is 286 KB gzipped (2026-11-21), the in-browser flasher's `esptool-js` and `jszip` being most of the growth; it is served from flash, so the 4 MB OTA slot is not at risk.
   - MCU disk buffers: `< 64 KB` internal RAM.
   - FPGA BRAM utilization for disk: none for the Disk II (image store in DDR3, dirty bitmap in distributed RAM); ProDOS staging 1 block; no cache-tag array (6.1).
3. **Data Integrity & Wear Leveling**:
   - Floppy write-backs to the SD card are deferred as in FR3.1 (head step, motor-off, eject, or 2 s after the last write); ProDOS block writes are write-through (FR3.2).
   - SD filesystem must maintain FAT32 / exFAT consistency.
4. **Boot Time**:
   - ESP32-S3 initialization and supply check: `< 800 ms` from USB-C attach (§2.2.3.5).
   - Main rail on and the bitstream configured from flash: `< 0.5 s`; DDR3 calibrated about 0.1 s after that (target; the DDR3 initialisation itself is about 1-2 ms, 6.2).
   - ROM load from SD or flash into BRAM: `< 500 ms` after SPI ready.
   - CPU released from reset (Apple //e boot screen): `< 5.0 seconds` from USB-C attach. The FPGA boots from flash (4.2); a new `/fpga` bitstream adds a one-off flash update of about 30 s (estimate, O5); the figure includes re-mounting the saved disks (about 0.5 s). The target can drop to `< 3.0 seconds` once the JTAG spike confirms the flash boot.
   - Wi-Fi AP / Web UI accessible: `< 2.5 seconds`.

   The CPU stays in reset until DDR3 calibration and the ROM load finish. The numbers are budgets, not measurements.

---
## 15.2 System Verification & Acceptance Tests

| Req | Area | Test | Pass criterion |
|---|---|---|---|
| 2.2.3, 2.2.3.5 | Power | Standard 5.0 V USB-C input (5V @ 3A, Port 1) | `+5V_MAIN` present from the input (rev1, no switch); AMS1117-3.3 regulates `+3V3_ESP`; Tang SOM bucks regulate `+1V0`, `+1V5`, `+3V3_FPGA`; all rails within ±3% |
| 2.2.3, 2.2.3.5, FR3.3 | Power | Rev1: lab supply at 5 V / 3 A current limit; also a 3 A charger or power bank (no charger-class detection in rev1) | System boots normally into virtual disks (.dsk / SmartPort); zero high-voltage dependencies on mainboard |
| 2.2.3, 2.2.3.5, FR6.4 | Power | Rev2 only: brownout test (supply dips below 4.38 V) | MAX803 supervisor drops `SUPERVISOR_PG`, and Schottky `D_RST1` clamps CPU `RESB` instantly to GND; error LED blinks brownout code |
| 5.2.2 | Power (Add-On) | Rev 2 Iron Wing 12V Barrel Jack test | 12V DC applied via 5.5x2.5mm center-positive barrel jack (`J_DC12`); reverse-polarity clamp protects circuit if inverted; `+12V_DISK` soft-starts; LT1054 inverts -12V; real vintage Disk II and UniDisk 3.5 drives boot |
| 5.2.3 | Expansion (Add-On) | Rev 2 Gold Wing Daisy-Chain & Jumper test | Two Gold Wings chained coplanarly via the PCIe x8 bus (`J_BUS_IN` fingers into the preceding `J_BUS_OUT` socket); Wing 1 jumpered for Slot 4 (Mockingboard), Wing 2 jumpered for Slot 2 (Super Serial Card); both cards decode address space without bus contention; all 4 power rails (+5V, +12V, -12V, -5V) within ±5% |
| 4.2 | Back-feed | `5V_MAIN` off, ESP32 running | No voltage appears on FPGA I/O lines; the Gowin cable does not power the board |
| 2.2.4, 2.2.1 | Clocks | Oscilloscope | 14.318 MHz within the oscillator's rating; PHI2 high and low pulse widths at least 62 ns at 7.16 MHz |
| 2.2.1 | CPU bus | Scope at 1.02, 3.58 and 7.16 MHz | Address-to-data paths meet the W65C02S 3.3 V figures (2.2.1) with at least 10 ns of margin |
| FR1.2 | CPU bus | RAM test program, 24 h at 7.16 MHz | No errors |
| FR1.2, FR2.2 | DDR3 | Memory test, 24 h | No errors; shadow readback by the ESP32 matches CPU writes |
| FR2.1, FR2.2 | Video | Reference screenshots for text 40/80, lo-res, hi-res, double hi-res, mixed mode | Match; accepted by at least three displays; one repeated or dropped frame about every 55 s |
| FR2.3, ch. 7 | Audio & Mockingboard | Cycle-accurate `$C030` clicks and Soft Mockingboard stereo music over HDMI (e.g. *Ultima IV/V* intro, *Skyfox*, *Music Construction Set*); volume settings in the Web UI (specified but not implemented, 7.5); the mb-audit and `mbtest` disks (7.7) | Audible in stereo with crisp tone and the measured-ladder level steps (7.2.4); 6522 Timer 1 interrupts trigger music sequencer without CPU slowdown; zero clipping at peak volume |
| FR1.5, ch. 8 | Real-Time Clock | Dallas DS1216/DS1315 No-Slot Clock unlock & ProDOS date stamping (`NS.CLOCK.SYSTEM` or native ProDOS 2.4.x / 2.0.3) | 64-bit phantom knock unlocks clock without disturbing ROM reads; 64 BCD time bits stream on D[0]; ProDOS files stamped with current network-synced date/time; zero slot conflicts |
| FR3.6, ch. 9 | Co-Processor | Microsoft Z-80 SoftCard CP/M 2.2 Boot & Handoff | Store to `$C500`: 65C02 parked (`PHI2` low, `BE` low), TV80 Z80 core (2.045 MHz) takes over; CP/M 2.2 boots to `A>` from Slot 6 Disk II; a Z80 access to `$E500` cleanly resumes the 65C02. **2026-11-05: `CPM1.PO` (2.20B, regression disk) and `CPM223MS.dsk` (2.23 60K, adopted, decision 32) boot to `A>`; `DIR`, `STAT` and MBASIC work on both, with 26,483 and 30,579 bytes free in MBASIC. On 2.23, drive 2 read, write and format, GBASIC hi-res, Ctrl-Reset, WordStar 3.00, Turbo Pascal 3.01A compile and run, dBASE II, SuperCalc, CalcStar and FORTRAN-80 work. CP/M 3.1 stops with `NO Z80 FOUND` in slot 5, as it requires slot 4.** The card is built into the `cpm` profile only (decision 61). |
| FR1.1, ch. 6 | CPU speed | 1.023 / 3.58 / 7.16 MHz from the Web UI *CPU Speed* dialog or the console `turbo`; the Disk II auto-slow and its ~1 s tail; `$C0xx` and slot cycles at Apple timing | **2026-11-15: `sim/tb_speed_cfg.v` PASS** — PHI2 high phase 56/16/8 ticks at 1.023/3.58/7.16 MHz, a `$C000` read still 56 ticks at 7.16 MHz, and the auto-slow holding 56 ticks with the Disk II motor on and for ~1024 scanner ticks after it stops (then back to 8). On the board: `turbo` prints wanted vs FPGA-reported and the rate survives a power cycle and a bitstream reload; an image without `0x49` reads `absent` and stays at 1.023 MHz. |
| FR4.3, 3.3 | Hardware I2C RTC | Onboard DS3231MZ `U_RTC` (addr 0x68) with a CR2032 on `J_RTC_BAT`; cold boot with Wi-Fi disabled | Detected on boot; reads valid battery time; sets ESP32 system clock within 20 ms of boot; pushes OP_RTC_SYNC to the FPGA when the SPI link is up and before the CPU is released; ProDOS files correctly timestamped without Wi-Fi; SNTP sync disciplines RTC when online |
| FR4.1, FR4.2 | Serial | A terminal program on the //e (or BASIC `PRINT`/`INPUT` on the 6551 at `$C098`) types `AT`, `ATDT host:port` and talks to a BBS | `OK` and `CONNECT <baud>` appear on the //e, remote text arrives at the programmed baud, typed characters reach the remote, `+++`/`ATH` hangs up and DCD drops. Simulated: `sim/tb_ssc.v`. On the board: ACIA, DIP switches and modem verified; the corrected SY6551 decode and the 341-0065 ROM (`PR#1`/`IN#1`) are patches pending ~0.7 ns of `clk_bus` margin. |
| FR3.1, FR3.2 | Disk | DOS 3.3 and ProDOS boot from `.dsk`; copy files; mount a 32 MB volume | Pass; changes appear on the SD card within 2 s of the last write, and on eject |
| FR3.5 | Disk | Mount two floppies and two volumes, power-cycle, then warm reset | The same mounts are present after each; a deleted image shows the "not found" warning in the Web UI and console and the other mounts are unaffected |
| FR3.2 | Disk | ProDOS 8 2.0.1 or later, and an older ProDOS | Two slot 7 volumes appear; the block entry works on both |
| FR3.1, NFR3 | Disk | Power cut during a write | At most 2 s of writes lost; the volume stays consistent |
| FR1.5 | Compatibility | Apple's diagnostics disk, AppleWorks, and a set of about 20 games and utilities across DOS 3.3 and ProDOS, including titles known to use the floating bus | Run correctly at 1 MHz; failures logged with the software name |
| FR1.4 | Input | Key-to-screen latency from the Web UI and the serial console | Under 50 ms |
| FR6.5 | Fault reporting | Remove the ROM, then the SD card, then boot, and confirm the failures are reported in the Web UI and console without the Apple running | The matching messages appear in the Web UI `GET /status` and the serial log; the Apple picture carries nothing overlaid |
| FR6.5 | Wireless setup | Join a home network from the Web UI Wi-Fi page | The machine joins the router and shows its IP address in the Web UI |
| FR6.5, FR1.5 | Buttons | RESET short and 2 s hold; MENU and CAPTURE presses (expected: no action in Rev 1) | Warm reset, then cold reset with the ROM reloaded and disks re-mounted; MENU and CAPTURE do nothing and the boot continues |
| FR7 | Capture | In a hi-res game: `GET /api/screen/capture`, the console `capture`, or the Web UI, and a text-mode capture | PNG/BMP matches the screen without the boot splash; the 40/80-column text dump matches. The memory dump, cheats and pause are not implemented (15.5). |
| FR5.6, 4.2 | OTA | FPGA update over Wi-Fi and by copying a file to `/fpga`; power loss during the update; ESP32 firmware rollback | New bitstream is offered in the Web UI, flashed once, moved to `/fpga/installed/` and boots from flash on later power-ups; a failed update lights the error LED and leaves the file in `/fpga` for the next power-up |
| 2.2.3.2, 2.2.3.3 | Rev2 only: charger classes | Power from a 0.5 A USB-A port, a 1.5 A charger and a 3 A charger; repeat the weak sources with MENU held at power-up; pull the supply down under load | Default: main rail off and error LED 1 Hz; with MENU held, the hold state is reported and Start Machine runs it. 1.5 A: same as default, with message 3. 3 A: machine boots. If `V5_SENSE` stays below 4.5 V for 50 ms the main rail is cut and the brownout blink code shows |
| 4.2.5, 2.2.3.5 | Recovery | Corrupt the flashed bitstream, then power up with a good file in `/fpga/sram` (SRAM load) and separately reflash over the serial `FPGA_FLASH` command | The SRAM image boots once and is lost on power-off; `FPGA_FLASH` erases, programs, verifies and reboots, and the image persists. A Gowin-cable design survives power cycles while `/fpga` is empty |
| 5.2.3 | Gold Wing pinout | Plug a known Apple IIe card (Super Serial Card) into a Wing set to slot 2; press RESET | Card is selected at `$C0A0`; reset reaches pin 31; data bits are in D0-D7 order |
| 5.2.5, FR1.4 | Carbon Wing keyboard | Real //e keyboard on `J_KBD1`: type in Applesoft, hold a key, press Ctrl-Reset, press Open/Solid Apple in a game, and type on a USB keyboard at the same time | Keys appear as typed; repeat starts after about 0.5 s; Ctrl-Reset resets the machine; both keyboards feed one latch; no lost or doubled keys at 7.16 MHz |
| 5.2.5, FR1.4 | Carbon Wing paddles | Paddles and a joystick on the 9-pin and 16-pin ports; a paddle test program; annunciator and strobe outputs on a scope; buttons from the port, the keyboard and a gamepad | Paddle values span 0-255 and track a real //e within one count; annunciators follow `$C058-$C05F`; PB0-PB2 are the OR of all sources; each axis uses its selected source |
| 5.2.3, 5.2.5 | Bus integrity | Gold Wing and Carbon Wing chained; scope on D0-D7, A0-A15, `PHI2` and the remaining HDMI guard pins (SO-DIMM 59/63/65/67/69) at 7.16 MHz | No contention on D0-D7 (the Wing drives only in its own read cycles), no extra edges on A0-A15, no activity on the remaining guard pins, HDMI picture clean |
| 3.5, 7.6 | Dual audio output | Apply HDMI and the J12/PAM8403 path simultaneously; play a 1 kHz stereo tone through the module and Soft Mockingboard; check HDMI and the J12 L/R levels on a scope/audio analyser; with the mainboard off, apply 5 V to J13 and verify no current flows back into `+5V_MAIN` | HDMI audio and video stay clean; J12 line-out is stereo, about 2.1 Vrms, no power-up pop, no audible jitter; PAM8403 outputs drive the speakers; D4 blocks backfeed (no voltage/current on `+5V_MAIN`); `I2S_BCK` = 3.072 MHz, `I2S_LRCK` = 48 kHz; no activity on guard pins 59/63/65/67/69 |
| 5.2.5 | No-Wing fallback | Enable the Wing keyboard and game port with no Wing fitted; unplug the Wing while running | Within 15 ms the FPGA answers `$C000`, `$C010` and `$C06x` itself from Copper events; message 23 shows; no hang |
| NFR | Thermal | One hour of running | No part above its rated temperature (IR camera) |
| 19.1 | EMC | Near-field pre-scan with USB-C and HDMI cables | Findings recorded (formal testing is for a product release) |


---

## 15.3 Rev1 Production Verification (2026-10-18)

The final Rev1 mainboard (`Hardware/mainboard/kicad/Q2e_Mainboard.kicad_pcb`) was re-verified and the fabrication packages regenerated before release:

| Check | Command | Result |
| All checks (single entry point) | `python tools/check_all.py` | 4/4 PASS (SSOT, ERC/netlist, board, production package) |
|---|---|---|
| Design rules | `kicad-cli pcb drc --refill-zones --save-board` | 0 errors, 0 warnings, 0 unconnected |
| Schematic ERC + pin plan | `python Hardware/mainboard/check.py` | ERC 0; 0 mismatches across 78 SOM pins and 98 `J_EXP_BUS` pins |
| SSOT mirrors | `python tools/check_ssot.py` | 0 mismatches (FPGA pins, ESP32 pins, partitions, turbo LED, `J_EXP_BUS`) |
| Board invariants | `python Hardware/mainboard/board_check.py` | 0 failures; 773 vias (346 GND); In1 GND 93.0 %; B.Cu pour 76.6 %; min power width 0.20 mm |
| JLCPCB package | `python Hardware/mainboard/generate_jlcpcb_fab.py` | Gerbers + drill + BOM + CPL regenerated from the saved board (audit export of every top-side SMD part; the order uses `kicad/production/`) |
| Production package | `Hardware/mainboard/kicad/production/` | Gerbers/drill/maps and `netlist.ipc` regenerated (773 via records); BOM/positions (Fabrication Toolkit plugin) list all 188 parts |

- **Via stitching:** 346 GND vias (1.92 per cm²); nearest-neighbour median 3.0 mm, largest gap 10.1 mm; 7 mm perimeter fence; return vias placed within 1.1-2.4 mm of every TMDS/USB/SD/SPI signal via; stitching added at all seven mounting holes and inboard of `J8`.
- **As-built I²S:** SO-DIMM 51 (`P11`) = `I2S_BCK`, 53 (`T11`) = `I2S_DIN`, 57 (`R11`) = `I2S_LRCK`. The SOM sheet labels, PRD 4.1.5, PRD 3.2, chapter 7, `Code/RTL/tools/pins.csv` and the generated `Code/RTL/src/*.cst` agree with the PCB copper (the earlier LRCK/DIN swap is closed).
- **Assembly split:** the production BOM/positions list all **188** parts (no part is marked DNP on the board since 2026-10-19); JLC places **161** on Standard PCBA (for `J6`) and the **27** hand-fit parts are unticked in the JLC order (list in `BOM.md`). See `Hardware/mainboard/README.md`.
- **Schematic parity:** `kicad-cli pcb drc --schematic-parity` reports only benign classes — NC/extra pads without schematic pins (88), `J4` `DAT1`/`DAT2` pull-up net names (`Net-(J4-DAT*)` vs `SD_DAT*`; same connectivity), footprint field metadata (LCSC/Description), DNP attribute differences on hand-fit parts, and `J12` shield pins 4/5 with no footprint pads. No signal-net conflict remains.
- **SOM J2 microSD keep-out:** not required for rev1 (the module SD slot is unused); restore before rev2 uses it (PRD 3.4.6).
- **Still to run on hardware:** the acceptance tests in 16.2 (bring-up, clocks, video/audio, disks, wireless, thermal). This section records the design/fabrication release, not a bench sign-off; bench results are logged in 16.4.

## 15.4 Rev1 Bench Bring-up Results

Current results on real Rev1 boards, one row per item. A test is only marked **Pass** when its full 16.2 criterion is met; partial results say what is still open. Assembly faults fixed on the bench are not recorded.

| Date | Area | Test | Result | Notes |
|---|---|---|---|---|
| 2026-11-17 | Disk | S6D1/S6D2 & S7D1/S7D2 R/W, HD `ro:true` (`$2B`), and distributed-RAM dirty-map write-back (`default` bundle) | **Pass** | Floppy dirty-map walk **12–31 ms** (down from 1.6 s; ~0.41–0.43 s total settle+save, meeting 2 s NFR). `SAVE`/`RUN` across eject/remount passed on S6D1, S6D2, S7D1, and S7D2; `S7D2` mounted `ro:true` returned `WRITE PROTECTED` (`$2B`). |
| 2026-11-11 | Video | Boot splash framebuffer, 720 x 480 (decision 45) | **Partial pass** | Sent in 0.48 s, address and footer drawn, the //e boots TotalReplay after release. Benches `tb_ddr3_port` and `tb_fb_video` pass. Still open: the picture checked on a screen, and the Wi-Fi failure lines. |
| 2026-11-02 | Disk | ProDOS 2.4.2 `.woz` autoboots from S6D1 | **Pass (bring-up)** | Bitsy Bye menu on 4 of 4 ESP32 restarts. |
| 2026-11-04 | USB | File transfers in checked 4 KB packets, both ways, tools and page (`test_transfer.py --long`, `transfer.test.js`) | **Pass** | Correct with 20% of packets damaged, shortened or lost. Failed upload keeps the old file; mounted disk refused. ProDOS image 40 of 40 (3 resends); 32 MB Total Replay in 389 s (7 resends). Page: upload and download identical at 115200. Not run: unplugging mid-transfer. |
| 2026-11-04 | Disk | Write-back, S6 `.woz` and S7 `.po`: `DELETE`, `SAVE`, then unmount at once | **Pass, except 2 s** | Files changed on the card and the programs ran after remounting from them; WOZ CRC zeroed; boot and `CAT` changed no bytes. Floppy can take about 3.6 s, not 2 s (§10.1). Not run: power cut, card write failure on the board. |
| 2026-11-06 | Disk | S6 save timing and faults, DOS 3.3 | **Pass, except 2 s** | Walk 1.61 to 1.67 s; a `SAVE` is on the card 6 s after its CR, an 8 KB `BSAVE` 14 s, both drives 28 s (one walk at a time). Eject waits for the save. Image deleted, cut short or too long: rebuilt from DDR3. A mounted image can't be deleted or uploaded over, whatever the path spelling. Write protect: `WRITE PROTECTED`, nothing saved. Not run: read-only file, a real card write or close failure, out of file handles. |
| 2026-11-02 | Disk | Total Replay `.hdv` autoboots from S7D1, with S6D1 also mounted | **Pass (bring-up)** | Attract mode from restarts and a cold boot; slot 7 boots first. One game reached its title screen. Search typing, gameplay and sound not tested. |
| 2026-11-01 | System | `q2e.fs` with a W65C02S in `U12` | **Pass (bring-up)** | Boots to the Apple //e prompt on HDMI. Not the full FR1.5 compatibility test. |
| 2026-11-01 | Self-test | Unattended boot self-test (`Documents/Guides/SELFTEST.md`), release `selftest-final` (`Release/selftest_fpga_2026-11-01.fs`) | **Pass: 13 of 13** | FPGA ID, SPI link (5,000 x 192 B at 28.6 MHz, 0 bad both ways), Y_OSC1, both PLLs, HDMI HPD, DDR3, 65C02 CPU, SOM SD (J2), RTC, PSRAM (8,064 KB), Mainboard SD, Wi-Fi/NTP + RTC set, USB host 5 V switch. |
| 2026-11-01 | CPU | W65C02S runs the self-test program from the FPGA at 1.023 MHz (`Code/RTL/src/cpu_test.v`) | **Pass** | Reset vector, A0-A15 walking 1, D0-D7, RAM, ALU, decimal mode, stack and 65C02-only opcodes. |
| 2026-10-31 | CPU socket | All 37 `U12` / `U11` signals with the signal generator (`selftest_sig_gen`, `src/cpu_siggen.v`), probed at the socket | **Pass: 37 of 37** | Every line at its expected frequency (`Documents/Guides/SELFTEST.md`). `SOB` 3.3 V (pull-up `R34`); `VPB` and `MLB` ~0 V (unconnected CPU outputs). |
| 2026-11-07 | CPU socket | All 28 `U11` SRAM pads with the signal generator (`selftest_sig_gen`, `src/cpu_siggen.v`), probed at the footprint | **Pass: 28 of 28** | Mode 0, every pad at its expected frequency through the address/data scramble (2.2.2.1). Covers the five SRAM-only nets (`SRAM_A16` 1.32 kHz, `SRAM_A12` 659 Hz, `CE#` 330 Hz, `OE#` 165 Hz, `WE#` 82 Hz) and the 23 bus taps, which the 2026-10-31 socket sweep could not reach at the pad. `U12` and `U11` empty, SRAM-only image, 10x probe. Not run: all-high/all-low (modes 2-3) and a two-channel short check; the part's own read/write function. |
| 2026-10-31 | CPU socket | `RDY` (`N14`, open drain, 4.7 kΩ pull-up), scope | **Observation** | Rises are RC-limited (τ ≈ 0.4-0.5 µs, ≈ 100 pF with the probe), ~0.45 µs to the 2.0 V input-high level. Gateware must release `RDY` that long before the CPU samples it (costs turbo wait states, not correctness). Rev 2: 1-2.2 kΩ pull-ups on `RDY`/`IRQB`/`NMIB`. |
| 2026-10-31 | DDR3 | SOM DDR3 (Gowin DDR3 IP + `src/ddr3_tester.v`) | **Pass** | PHY calibrated; 8-bank bursts, byte mask and walking bits read back with 0 errors. DDR3 user clock 100.35 MHz (99.56 required), no hold violations. |
| 2026-10-31 | Pin plan | DDR3 IP placed together with the 1.5 V mainboard pins | **Fail (LEDs) / Pass (inputs)** | `PR2034`: `LED_RUN`, `LED_DRV1`, `LED_DRV2`, `LED_TURBO` share I/O blocks with the DDR3 command OSERs (B7, D8, R6, E6) and cannot be used with DDR3. `SW_RESET` and `HPD_N` work. Erratum and rule in PRD 4.1.4, decision 28. |
| 2026-10-31 | SPI link | FPGA master on `clk_bus` / ESP32 SPI2 slave through the GPIO matrix, `COPPER_IRQ` handshake, 16 B and 4 KB frames, speed sweep 7.2-57.3 MHz | **Pass to 28.6 MHz both ways: 2.68 MB/s each way (4 KB frames)** | 0 errors to 28.6 MHz. At 57.3 MHz MOSI passes and MISO fails (slave output delay through the matrix). PRD 12.1 "up to 40 MHz" not reached. A 4 KB page moves in ~1.5 ms. |
| 2026-10-31 | Programming | ESP32 over JTAG through `U9` (`JP1` 1-2; `Tools/fpga_sram_load.py`, `Documents/Guides/PROGRAMMING.md` 5) | **Pass** | IDCODE `0x0000081B`. SRAM load from the SD card 5.0 s, from the PC over USB serial 6.6 s at 2 Mbaud. SOM flash (XT25F64, JEDEC `0B 40 17`) written with GW2A instruction `0x16`: erase, program, verify, reload in 16 s; the FPGA boots from it after a power cycle. |
| 2026-10-31 | Programming | Gowin cable on `J5` (`JP1` 2-3) | **Kept in view** | The mainboard side checks out (VREF 3.3 V, TMS/TDI pull-ups through `U9`, no shorts, `U9` Ron 3.7 Ω TCK / 6.7 Ω TDO), but the cable enumerates and finds no device. The ESP32 path above covers all bench programming. |
| 2026-10-31 | Clocks | `Y_OSC1` against the SOM 27 MHz (34,754 counts ± 1 %); bus and pixel PLL lock | **Pass** | A ppm check needs a frequency counter. |
| 2026-10-31 | Video/Audio | HDMI colour bars and 1 kHz tone (`som_test`); HPD in the self-test | **Pass (bring-up)** | All four TMDS pairs and HDMI audio packets work. Not the full FR2.1/FR2.2 video test. |
| 2026-10-31 | Audio | PCM5102A `U19` line-out on `J12` from FPGA I²S (`src/i2s_test.v`) | **Pass** | Left ~442 Hz, right ~884 Hz through the PAM8403. Production 48 kHz clocking comes with the real audio gateware. |
| 2026-10-31 | LEDs | Turbo NeoPixel `LED5` from the FPGA (`src/neopixel_tx.v`), Status NeoPixel `LED2` from the ESP32 | **Pass** | Colours in the right order: both inverter stages (B7) work as designed. |
| 2026-10-31 | Buttons | RESET `SW3` to FPGA ball T2, internal pull-up | **Pass** | Press, hold and 2 s long press detected. The warm/cold reset actions (FR6.5) need the CPU gateware. |
| 2026-10-31 | Wireless | ESP32-S3 Wi-Fi station and SNTP (`wifi_ntp.c`) | **Pass (bring-up)** | Joins the AP, syncs NTP and sets the DS3231. Range/throughput and BLE (FR5) not tested. |
| 2026-10-30 | FPGA | SOM boots its bitstream from its own flash on the mainboard | **Pass** | `FPGA_DONE` high at ESP32 GPIO 40, `LED_DONE` lit. |
| 2026-10-30 | ESP32 | Boot and firmware upload over USB-C (CH340C auto-reset) | **Pass** | `LED_DONE` lights during an upload when no SOM is fitted (`FPGA_DONE` has no mainboard pull; errata B14); with a SOM it shows the real DONE state. |
| 2026-10-30 | SD card | microSD through the ESP32 (SDMMC 1-bit) | **Pass** | Card detect, FAT mount, write/read-back. The FR3 disk tests need the FPGA. |
| 2026-10-30 | RTC | DS3231MZ `U5` on I²C, CR2032 backup | **Partial pass** | Detected, keeps time across power-off. Still open from FR4.3: system clock set within 20 ms of boot, and `OP_RTC_SYNC` to the FPGA. |
