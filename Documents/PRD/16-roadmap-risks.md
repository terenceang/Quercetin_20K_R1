# 16. Roadmap & Risks

> Part of the Q2e PRD, see [index](00-index.md).

## 16.1 Project Roadmap & Implementation Milestones (Milestones 1 to 13)

Order: prove the risky parts first (Milestone 2), then design the board, then bring it up, then build the features on a working board. Each milestone has an exit check. No dates are set.

- [x] **Milestone 1: Project Structuring & Foundation**
  - Establish `Code/RTL/`, `Code/Firmware/`, and `Code/Web/` project directories.
  - Set up ESP32-S3 PlatformIO with ESP-IDF configured for N16R8 (16 MB flash, 8 MB octal PSRAM, SD on GPIO 3/7/8).
  - Scaffolding of React 19 + TypeScript + Vite web application with automated gzip C-header exporter.
  - Authoring master `README.md` and the first PRD draft (`PRD/`).
- [ ] **Milestone 2: De-risking Spikes (before the board layout)**
  - **USB-C current check (rev2; rev1 uses fixed Rd and a lab supply):** read the CC-pin voltages with the ESP32 ADC from several real chargers (3 A and 1.5 A) and a USB-A to USB-C cable, to confirm the thresholds in 2.2.3.2.
  - **DDR3 spike (section 6.2):** build the nand2mario controller (or the mobilinkd fork) for the Tang Primer 20K with Gowin EDA 1.9.11.03 and run a memory test on the module's 128 MB, including a random single-word write pattern like the CPU write snoop, repeated across power cycles and over one hour of warm-up (go/no-go; fallback is the Gowin IP). Simulate the arbiter with the reference testbench first.
  - **Stub synthesis:** DDR3 controller plus HDMI (48 kHz audio) plus video and frame buffer, to replace the LUT and BRAM estimates in 6.1 with real numbers, and run the Gowin power estimator on it (the module's 0.5 A figure may not cover this design).
  - **ESP32 RAM spike:** a firmware stub with Wi-Fi, BLE HID, HTTP, SD and a transfer buffer on an N16R8 board, measured with PSRAM on and off, to see how much internal RAM the stack needs. The same stub tests BLE HID pairing with a passkey and WPS alongside the access point.
  - **ESP32 JTAG spike:** load a bitstream into the Tang Primer 20K's SRAM from an ESP32 (bit-banged JTAG), to confirm the OTA path in 4.2.
  - *Exit:* decisions on the DDR3 approach and ESP32 module, measured LUT, BRAM and RAM figures, and confirmed CC-pin thresholds.
- [x] **Milestone 3: Mainboard Design**
  - Schematic and layout from chapters 2-5 (HDMI connector circuit per 3.1): SO-DIMM socket, WDC 65C02, 128K x 8 SRAM, 14.31818 MHz oscillator, USB-C 5 V power input, ESP32-S3-WROOM-1-N16R8, microSD, HDMI, USB, status header, Gowin JTAG header, and the shared PCIe x8 expansion bus (`J_EXP_BUS`, which also carries the Disk II signals).
  - Reviews: check the pin plan (4.1.2, chapter 13) against the schematic images; review power (rails, back-feed, sequencing in 2.2.3.5); electrical rule check.
  - Fabricate and assemble the prototype.
  - *Exit:* assembled boards in hand. **Rev1 production release 2026-10-18:** final 4-layer 150.0 x 120.0 mm board (DRC/ERC clean, 346 GND stitching vias), fabrication package in `Hardware/mainboard/kicad/production/` — 188 parts in the production BOM/positions, 161 JLC-placed on Standard PCBA, 27 hand-fit (as of 2026-10-19: `F2` moved to hand-fit, `J6` to JLC assembly, and DNP cleared on the board) (verification record in PRD 15.3).
- [ ] **Milestone 4: Board Bring-up**
  - Power (rev1): 5 V from a lab supply or USB-C (fixed Rd), the 3.3 V rails and the Tang module bucks; ESP32 boots over USB-C; the MENU button does not stop the boot in Rev 1.
  - Clocks: the 14.318 MHz oscillator measured; the module's 27 MHz present.
  - FPGA: the Gowin cable programs a first bitstream; the FPGA configures; status LEDs and DONE work.
  - CPU: the W65C02S runs a test ROM from BRAM; SRAM read and write checked.
  - *Exit:* power, clocks, ESP32 and a CPU test program verified on the board.
- [ ] **Milestone 5: SPI Interconnect & Storage Engine**
  - Implement the 1-bit SDMMC driver on ESP32-S3.
  - Implement single-CS SPI slave protocol with channel IDs (disk, serial, network/control) on ESP32-S3 with DMA.
  - Implement Disk II 6-and-2 GCR encoding/decoding and track loader.
  - Implement the disk library and `mounts.json` persistence (FR3.5).
  - *Exit:* the ESP32 and FPGA exchange data at the target rate and an image loads from the SD card.
- [ ] **Milestone 6: FPGA Core Migration & Integration**
  - Port Apple //e glue logic (MMU, IOU, video, slot decode) in Verilog to Tang Primer 20K (GW2A-18); the CPU is an external WDC 65C02.
  - Production DDR3 controller and PHY (from the Milestone 2 spike): RAM shadow, video fetch and the disk and block caches.
  - Implement the Disk II controller and the DDR3 bit-stream image store (`disk2_store.v`; no track BRAM).
  - Implement the slot 7 ProDOS block driver ROM in the FPGA, then the SmartPort layer on top of it (FR3.2).
  - Implement integrated Soft Mockingboard (dual 6522 VIAs + dual AY-3-8910 PSGs) with cycle-accurate Timer 1/2 interrupts and 48 kHz stereo digital mixing (§7).
  - Implement integrated Microsoft Z-80 CP/M SoftCard (TV80 core, address translation unit, `$C500` CPU switch) in Slot 5 (§9).
    - [x] Done: `src/z80_softcard.v` + vendored TV80; boots CP/M on the board from a slot 6 disk — 2.23 60K (adopted, decision 32) and 2.20B (regression disk, and the sim bench's default). The whole-machine bench `sim/tb_softcard_boot.v` runs the same path, at hours per run. The handshake and the map are the corrected ones (PRD 17 decision 31), not the `$C0D0`/`$C0D1` and 4/12 KB windows this line was written with.
    - [ ] Outstanding: CP/M 3.1 (needs slot 4, decision 32; slot 5 stops with `NO Z80 FOUND`). Turbo (§9.5) is done as a setting rather than a card or key: Web UI *CPU Speed* / console `turbo`, 1.023 / 3.58 / 7.16 MHz (decision 62).
  - Implement Dallas DS1216 / DS1315 No-Slot Clock living transparently in motherboard ROM space (§8) with ESP32 SNTP time synchronization (`OP_RTC_SYNC`).
  - HDMI video and 48 kHz audio: direct raster with integer 2x scaling, exact VIC 2 timing.
  - *Exit:* the Apple //e boots to BASIC with video, keyboard, Mockingboard audio, and boots a disk image.
- [ ] **Milestone 7: Web UI & REST Server Implementation**
  - Implement ESP-IDF `esp_http_server` serving the embedded React UI.
  - Implement REST API endpoints for drive mounting, status polling, and file uploads.
- [ ] **Milestone 8: FPGA OTA Update**
  - ESP32 flash programmer (4.2): `/fpga` file or web upload (one-shot install, moved to `/fpga/installed/`), JTAG write and verify of the module flash, FPGA boots from flash, version register readback.
  - Power-loss test during an update.
  - *Exit:* a new bitstream installs over Wi-Fi and a failed update leaves the machine bootable.
- [ ] **Milestone 9: Serial, Network & Polish**
  - [x] Done: ACIA 6551 slot-1 card at `$C098-$C09B` with DIP switches (`src/ssc.v`, `sim/tb_ssc.v`) and the Copper Hayes AT + telnet modem (`src/ssc_modem.c`). The 341-0065 ROM path (`$C100`/`$C800-$CFFF`, `PR#1`/`IN#1`) and the SY6551 command/status decode correction are implemented as patches but do not close `clk_bus` timing, so Rev 1 ships register-only (decision 37). See 15.2.
  - Implement capture, memory dump and cheats (FR7).
  - Implement the LED blink codes in the ESP32 (FR6); the QR code and PIN are not planned for Rev 1 (15.6).
  - Complete end-to-end testing with popular Apple II software and games.
- [ ] **Milestone 10: Rev2 Physical Iron Wing (Modular Daughtercard)**
  - Design and fabricate the Rev 2 Iron Wing PCB mating with mainboard `J_EXP_BUS` (§5.2.2).
  - Autonomous 12V power stage: standard 5.5 x 2.5 mm center-positive DC barrel jack (`J_DC12`), P-FET reverse-polarity clamp, 1.5A PTC fuse, soft-start motor switch (`AO3401A`), and LT1054 −12V charge pump with two-tier protection (`Q_M12_SD` soft-switch clamp and `JP_MINUS12` air-gap shunt).
  - 3.3V $\leftrightarrow$ 5.0V level shifting (74HCT245 & 74LVC125) to 20-pin shrouded IDC (`J_DISK1`) and DB-19 (`J_DB19`) ports.
  - Implement real-drive gateware sequencer (Disk II and SmartPort packet state machines).
  - *Exit:* a real vintage 5.25" Disk II and/or 3.5" UniDisk SmartPort drive boots reliably with 12V DC wall adapter plugged into `J_DC12`.

- [ ] **Milestone 11: Rev2 FPGA-owned SD Hard Disk**
  - FPGA SPI-mode SD core on the module's microSD slot, slot 5 ProDOS driver ROM, raw card layout (FR3.4).
  - Host tool `tools/a2sd.py` to write the header and images, with a safety check that refuses non-removable drives.
  - *Exit:* ProDOS boots and reads and writes files on a raw card in slot 5, with data copied in from a PC.

- [ ] **Milestone 12: Rev2 Daisy-Chainable Apple //e Gold Wing**
  - Design and fabricate the Rev 2 Gold Wing PCB mating with mainboard `J_EXP_BUS` (§5.2.3).
  - Autonomous multi-rail power delivery: 12V barrel jack ($5.5 \times 2.5\text{ mm}$ center-positive `+`) with P-FET reverse-polarity clamp (`AO3401A`), 1.5A PTC fuse, LT1054 charge-pump inverter (-12V), and 79L05 regulator (-5V).
  - 3-position jumper (`JP_SLOT`) and onboard address decoding logic generating local `/DEVICE_SELECT` and `/IO_SELECT`.
  - Data bus gating (`74LVC245A`) for zero daisy-chain bus contention.
  - Daisy-chain verification: connect 2+ chained Gold Wings (e.g. Mockingboard in Slot 4, Super Serial Card in Slot 2).
  - *Exit:* physical vintage expansion cards operate reliably across daisy-chained Gold Wings.

- [ ] **Milestone 13: Rev2 Carbon Wing (Keyboard & Paddles)**
  - Design and fabricate the Carbon Wing PCB mating with mainboard `J_EXP_BUS` (§5.2.5): MAX II EPM570 CPLD, NE558, connectors, bus buffers.
  - CPLD logic for the //e keyboard path and the game I/O, simulated against the bus timing (§2.2.1.5).
  - FPGA side: release of the owned addresses, serial link, merge rules, Wing input capture (FR1.4, FR1.5, §12.4).
  - Confirm the //e keyboard connector pinout and matrix size (O11) before layout.
  - *Exit:* a real //e keyboard and paddles work in Applesoft and games together with Web UI and console input, with a Gold Wing in the same chain, no bus contention and a clean HDMI picture.

---

## 16.2 Key Technical Risks & Mitigation Strategies

| Risk | Why it matters | Mitigation / fallback |
|---|---|---|
| **DDR3 controller on the GW2A-18** | An Apache-2.0 controller for this exact module exists (nand2mario, 1,377 LEs, DDR3-800), but the upstream repository is dormant since 2022 and has no bursting. The video path, RAM shadow and disk caches all depend on it. | First FPGA task: a standalone memory test with the upstream or the mobilinkd fork, with a go/no-go checkpoint. Fallback: the Gowin DDR3 IP (about 1.1-2.2 K LUTs larger, 6.1.1). |
| LUT budget | The rough estimate is 60-98% of the device, unmeasured (6.1.1). | Run a stub synthesis (DDR3 plus HDMI plus video) early; cuts listed in 6.1.1. |
| CC-pin current detection (rev1) | Chargers implement the CC pull-up differently, voltage ranges overlap, and active/E-marked cables pull the unused CC pin to ~1 kΩ. | **Rev1: not applicable** — uses fixed 5.1 kΩ Rd pull-downs on CC1/CC2 for plain 5 V USB-C or lab supply power. |
| Physical drive 12V supply (rev2) | Dedicated external 12V DC power adapter required to drive vintage spindle/stepper motors. | Mitigated: Standard 5.5x2.5mm barrel jack with reverse-polarity P-FET, PTC fuse, TVS surge protection, and software/jumper −12V interlocks (§5.2). |
| ESP32 RAM | Wi-Fi, BLE, HTTP/TLS, SD and buffers could exceed the ~300 KB of internal RAM. | **Closed by design:** rev1 uses the N16R8 (8 MB octal PSRAM) with the SD card on GPIO 3/7/8, off the PSRAM pins 35-37 (chapter 13). |
| ESP32 as FPGA programmer | Gowin JTAG flash programming from the ESP32 is not confirmed for the GW2A-18 (4.2). | Prototype with a bit-banged loader; the Gowin cable on the header always works. |
| DDR3 calibration drift | The reference controller calibrates once at start-up; DDR3-800 timing could drift with temperature. | Test over one hour of warm-up (Milestone 2); re-run calibration at cold reset, or at idle, if drift shows. |
| Video depends on DDR3 | Aux RAM, the disk caches and the ProDOS volumes live in DDR3, so a DDR3 failure loses those (the display windows and ROM stay in block RAM). | The DDR3 spike in Milestone 2 is the gate for the rest of the FPGA work. |
| SPI slave protocol | The ESP32's SPI slave needs buffers queued before the master starts and has DMA length rules (12.2). | The two-phase handshake in 12.2; hold slave driver de-initialized until `FPGA_DONE` is high to avoid false CS assertions. |
| Rev1 scope against the LUT budget | Features such as SmartPort, capture and cheats push the estimate to 60-98% (6.1.1), with a Gowin DDR3 IP fallback at up to 100%. | Descoping order in 6.1.1; the stub synthesis decides. |
| SmartPort in the slot ROM | The driver (signature bytes, dispatcher, Status/Read/Write) does not fit the 256-byte slot page. | FR3.2 allocates 2 KB at `$C800`–`$CFFF` expansion space using standard Apple II slot expansion banking. |
| BLE pairing and WPS | BLE HID passkey entry and WPS alongside the access point are unchecked on the ESP32-S3. | ESP32 spike (Milestone 2); fallback is typing the Wi-Fi password in the Web UI and using a USB keyboard once for pairing. |
| Power budget with Wings (rev2) | An Iron Wing and a loaded Gold Wing can together draw more than 3 A of 5 V (2.2.3.3). | Measure in Milestone 10-12 (O8); fall back to giving the Gold Wing its own 5 V input. |
| Gold Wing bus integrity (rev2) | The CPU bus runs unbuffered over ribbon to up to 7 Wings at 3.3 V. | Slot cycles are stretched to 1.023 MHz; 50 cm ribbon limit; Milestone 12 measures the supported number of Wings. |
| Carbon Wing (rev2) | The //e keyboard connector pinout and matrix size are not confirmed, and real //e keyboards are scarce. | Confirm from the Apple IIe Technical Reference before layout (O11); the ESP32 path stays the default input. |
| Wing bus protection (rev2) | A faulty Wing could disturb the data or address bus. | Every Wing isolates the bus (5.2.3 item 7); scope test in Milestones 12 and 13; the Wing is optional. |
| Sipeed module supply | The design depends on one third-party module (Tang Primer 20K) and its pinout. | Buy spare stock for the prototype run; the SO-DIMM pinout is documented in 4.1.2. |
