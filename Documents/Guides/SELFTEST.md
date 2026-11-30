# Rev1 Unattended Boot Self-Test

Power on and observe the automated sequence:
1. **HDMI Bring-Up Sequence (0 to 13 seconds):**
   - **0..3s**: Standard SMPTE 8-bar color pattern with a 1 kHz sine on HDMI audio and ~442 Hz (left) / ~884 Hz (right) square tones on the PCM5102A I2S DAC (`U19`, `src/i2s_test.v`). Audio is not measured: listen for it.
   - **3..13s**: Quercetin //e Splash Screen detailing system credentials (hardware revision, gateware build, clocks, memory, audio, coprocessor).
   - The six simulated Apple //e video modes (40/80-column text, lo-res, double lo-res, hi-res, double hi-res) were removed on 2026-11-07: 12 s of boot time that verified nothing the result rows do not.
   *(Note: Pressing `SW_RESET` on the board at any time skips directly to the diagnostic console).*
2. **FPGA Subsystem Self-Test:**
   - Switches to the 90 x 30 text console on HDMI.
   - Tests: JTAG IDCODE (`0x0000081B`), 28.6 MHz SPI link (5,000 frames / 960 KB pattern verification both ways), Apple master clock (14.31818 MHz measured against the SOM 27 MHz, ±1 %), bus PLL (114.545 MHz) and pixel PLL (27/135 MHz) locks, HDMI hot-plug detect (`HPD_N`), the SOM DDR3 (Gowin DDR3 IP calibration, 8-bank bursts, byte mask, walking bits; `src/ddr3_tester.v`), the SRAM `U11` (IS61WV1288 128K x 8: data walk, full address sweep, retention; `src/sram_check.v`, which also holds the CPU off the bus while it runs), a fitted 65C02 (`src/cpu_test.v`), and the on-module MicroSD socket `J2` on the Tang Primer 20K SOM (`src/som_sd_test.v`). There is no LED test: the four LED pins share I/O blocks with DDR3, and DDR3 wins (PRD 4.1.4, decision 28).
3. **ESP32 Subsystem Self-Test:**
   - Progressively executes each ESP32 test with live progress and metrics:
   - Tests: DS3231MZ I2C RTC (detection at 0x68, 32.768 kHz oscillator ticking), 8 MB Octal PSRAM (pseudo-random PRBS fill and verify across 8 MB, 0 errors), MicroSD Card (SDIO/SPI initialization, FATFS mount, test sector write & readback), Wi-Fi & NTP (AP join, network time sync, RTC update), and USB Host 5V Power Distribution (TPS2051C switch enable, fault monitoring).
4. **Summary & Live Telemetry:**
   - Overall pass/fail count and system health verdict.
   - Status LED set to Green (all pass) or Red (any fail).
   - Real-time 250 ms live telemetry line with animated spinner monitoring HDMI hot-plug, the reset button and the SPI frame counter.

---

## Build & Flash Instructions

Which image and firmware to use for which job: `PROGRAMMING.md` section 1.1.

### Prebuilt Self-Test Suite (`Release/SelfTest/`)
All self-test FPGA bitstreams (`selftest.fs`, `selftest_cpu_sig_gen.fs`, `selftest_sig_gen.fs`, `cpu_min.fs`, `sram_test.fs`), merged ESP32-S3 self-test firmware (`selftest_esp32_merged.bin`), and the unified flash bundle (`q2e_bundle_selftest.zip`) are prebuilt into `Release/SelfTest/`. To rebuild everything in one step:
```powershell
powershell -ExecutionPolicy Bypass -File Tools/build_selftest_all.ps1
```

### 1. Build Individual FPGA Bitstream
```powershell
powershell -ExecutionPolicy Bypass -File Code/RTL/tools/build.ps1 -Top selftest
# Generates Code/RTL/impl/pnr/selftest.fs (Zero timing violations)
```

### 2. Build ESP32 Self-Test Firmware
```powershell
# Uses the dedicated -selftest PlatformIO environment (-DSELFTEST=1, no need to edit main.c):
pio run -d Code/Firmware -e esp32-s3-wroom-1-n16r8-selftest
```

### 3. Flash & Run Self-Test (End-User Windows Tool)
Double-click **`Release\Q2e-Flasher.bat`** (standalone zero-Python Windows tool using `Release\flash_bundle.exe`) → **`[6]`** to flash `q2e_bundle_selftest.zip` over USB-C, **`[7]`** to capture the self-test log + PASS/FAIL + `[SOM CHECK]` summary, or **`[8]`** for the deliberate SRAM troubleshooting sub-menu.

Alternatively, flash `Release/SelfTest/q2e_bundle_selftest.zip` using **WebFlasher** (USB-C in Chrome/Edge), **Web UI** (Wi-Fi OTA from a running Apple //e), or CLI:
```powershell
# Over USB-C:
python Tools/flash_bundle.py --bundle Release/SelfTest/q2e_bundle_selftest.zip --port COM49

# Over Wi-Fi OTA (from a running Apple //e; return to Apple //e over USB-C):
python Tools/flash_bundle.py --bundle Release/SelfTest/q2e_bundle_selftest.zip --host <board-ip>
```

---

## Test Execution Matrix

| Stage | Subsystem | Test Description | Verification Criteria |
| :--- | :--- | :--- | :--- |
| **Intro** | HDMI Audio/Video | 720x480p60 Colorbar + tones | 8 vertical color bars, active liveness indicator, 1 kHz on HDMI, ~442/884 Hz on the PCM5102A (by ear) |
| **Intro** | Splash Screen | Quercetin //e System Credentials Banner | Visual credentials card, double border, version & clock specifications |
| **FPGA** | FPGA ID | JTAG IDCODE (`0x11`) & USERCODE (`0x13`) via U9 | `0x0000081B` (GW2A-18) + bitstream USERCODE |
| **FPGA** | SOM Flash ID | JTAG SPI passthrough (`0x16`): JEDEC (`0x9F`) + Unique ID (`0x4B`) | 3-byte JEDEC ID + 64-bit factory-unique SOM flash UID (`[INFO]`) |
| **FPGA** | SPI Link | 5,000 frames (960 KB) at 28.6 MHz | Bidirectional frame integrity, 0 bad words, >2,000 fr/s |
| **FPGA** | Y_OSC1 14M | 14.31818 MHz frequency counter vs SOM 27 MHz | Measured within ±1.0 % (34,754 counts) |
| **FPGA** | PLL Clocks | Bus PLL (114.545 MHz) & Pixel PLL (27/135 MHz) | Both PLL lock flags asserted |
| **FPGA** | HDMI Video | Hot-plug detection line (`HPD_N` via Q_HPD) | Sink display detected (HPD HIGH), TMDS serializers active |
| **FPGA** | DDR3 SDRAM | Gowin DDR3 IP + `src/ddr3_tester.v` | PHY calibrated, 8-bank bursts, byte mask and walking bits read back (status bits 5-6) |
| **FPGA** | 65C02 CPU | W65C02S in U12 runs `src/cpu_test.v` program at 1.023 MHz | Reset vector read, A0-A15 walking 1, D0-D7, RAM, ALU, decimal, stack, 65C02 opcodes (frame byte 4) |
| **FPGA** | SOM SD (J2) | Tang Primer 20K SOM MicroSD (`src/som_sd_test.v`) | Card detect switch (D15), SPI init (CMD0/8/55/ACMD41/58/16), Sector 0 MBR signature 0x55AA verified |
| **ESP32** | ESP32 Chip ID | Factory eFuse Base MAC (`esp_efuse_mac_get_default`) | Unique 48-bit mainboard MAC address (`[INFO]`) |
| **ESP32** | DS3231 RTC | I2C DS3231MZ Real-Time Clock | Address `0x68` detected, 32.768 kHz oscillator ticking |
| **ESP32** | Octal PSRAM | 8 MB Pseudo-random pattern fill & readback | Entire 8 MB pool tested, 0 bad words |
| **ESP32** | Mainboard SD | MicroSD socket J_SD1 via ESP32 SDMMC host | Card mounted, sector write and readback CRC verified |
| **ESP32** | Wi-Fi / NTP | 802.11 b/g/n association & NTP time sync | AP connected, time synchronized, RTC programmed |
| **ESP32** | USB Host 5V | TPS2051C power distribution switch & fault line | Switch active 50 ms, fault line verified |

---

## Live Diagnostic Screen Layout

```
 QUERCETIN //e SELF-TEST SUITE                             FW: Oct 31 2026 11:00:00
 ========================================================================================
 --- FPGA SUBSYSTEM TESTS ---
  FPGA ID        [PASS]  JTAG IDCODE 0x0000081B (Gowin GW2A-LV18PG256C8)
  SPI Link       [PASS]  5000 frames (960 KB): FPGA>ESP 0 bad, ESP>FPGA 0 bad (9467 fr/s)
  SPI speed      [INFO]  SCK 28.6 MHz (3.58 MB/s on the wire), 1817 KB/s each way, bus 50% busy
  Y_OSC1 14M     [PASS]  14.31818 MHz Apple master clock within +-1.0 % (34,754 counts)
  PLL Clocks     [PASS]  Bus PLL 114.545 MHz LOCKED, Pixel PLL 27/135 MHz LOCKED
  HDMI Video     [PASS]  sink display DETECTED (HPD HIGH) (720x480p60 TMDS link active)
  DDR3 RAM       [PASS]  128 MB DDR3-800: calibrated, 8 banks, byte mask, walking bits OK
  65C02 CPU      [PASS]  W65C02S 1.023 MHz: A0-A15, D0-D7, RAM, ALU, decimal, stack, 65C02 opcodes OK
  SOM SD (J2)    [PASS]  SDHC/SDXC verified: SPI init OK, Sector 0 MBR signature 0x55AA readback valid
 --- ESP32 SUBSYSTEM TESTS ---
  DS3231 RTC     [PASS]  I2C DS3231MZ detected, 32.768 kHz oscillator ticking
  Octal PSRAM    [PASS]  8064 KB PRBS verified across 8 MB pool, 0 bad words
  Mainboard SD   [PASS]  FATFS mounted (J_SD1), sector write & CRC readback verified
  Wi-Fi & NTP    [PASS]  AP joined, NTP synchronized, DS3231 RTC updated
  USB Host 5V    [PASS]  switch enabled 50 ms, fault pin HIGH (no fault) (standby: HIGH)
 ========================================================================================
 SELF-TEST PASSED: 12 PASS, 0 FAIL        (All FPGA and ESP32 subsystem tests complete)

 | live: HDMI on  | RESET up   | link 14820
```

## RESET button and CPU socket

`SW_RESET` is debounced once in the FPGA (20 ms). A press skips the intro.

CPU test (`src/cpu_test.v`): ~9 ms after the bus PLL locks the FPGA releases `RESB` and runs a
fitted W65C02S at 1.023 MHz against a 256-byte test program (`tools/gen_cpu_test_rom.py` ->
`src/cpu_test_rom.hex`) served from the FPGA: ROM at `$FF00-$FFFF`, 1 KB RAM at `$0000-$03FF`,
reads elsewhere `$00`. The program first writes a walking 1 on the address bus (k to
`$0001 << k`, k = 0..15, checked by the FPGA), then checks the data bus, RAM, ALU, decimal mode,
stack and 65C02-only opcodes and writes `$AA` (pass) or `$EE` (fail) to `$C000`. With no CPU fitted nothing reads the reset vector and the row reads
"no reset vector fetch". RDY/IRQB/NMIB/BE (board pull-ups), SYNC and the SRAM `U11` pads are
unconstrained (inputs). Simulation: `tb_cpu_test` (also with faults 0-2).

## SPI frame (`src/selftest_link.v` on `src/spi_frame.v`)

One 192-byte frame each time the ESP32 raises COPPER_IRQ (SCK 28.6 MHz, mode 0). `spi_frame.v`
is the frame master shared with the `som_test` speed sweep (`src/spi_link_test.v`); it times
out a COPPER_IRQ that stays high, so the link never hangs.

FPGA to ESP32: byte 0 `Q`, 1 sequence, 2 status, 3 FPGA pattern-error count, 4 {video stage,
CPU test: reset vector read, done, program OK, address lines OK}, 5 check (`A5` XOR bytes 1-4
and 6-13), 6-12 CPU test detail (`cpu_test.v` `dbg`, low byte first: highest program byte read
`$FF00` + n, walking-1 writes seen (2 bytes), address (2) and data of the first write that broke
the walk order, {0, walk writes in order (5 bits), NMI vector read, IRQ/BRK vector read}),
13 SOM MicroSD status ({err[1:0], is_sdhc, read_pass, read_done, init_pass, init_done, card_present}),
14..191 sequence + i. Bytes 1-13 are latched at frame start. The ESP32 takes bytes 2-13 only
from a frame whose length, header, check and pattern are all right; any other frame is a MOSI
error (it fails the SPI test). Status: bit 0
Y_OSC1, 1 bus PLL, 2 pixel PLL, 3 HDMI sink, 4 RESET held, 5 DDR3 calibrated, 6 DDR3 test
passed, 7 one.

ESP32 to FPGA: command 1 = screen row, 2 = test pattern (the FPGA counts bad pattern frames in
byte 3). Rows have no check: the ESP32 repaints all 30 rows once a second, so a row received
corrupted heals. The SPI test fails if its 5,000 frames do not finish within 5 s.

Simulation: `python Code/RTL/sim/run_sim.py` (`tb_selftest`, `tb_spi_link_test`, `tb_full_system`).

## Special build: CPU-socket signal generators (`selftest_cpu_sig_gen` & `selftest_sig_gen`)

For scoping the board without a CPU. Both are built from `src/selftest.v` with `src/cpu_siggen.v` in place of the CPU test. **Always load signal generators into SRAM, never flash**, so a power cycle restores the self-test. The CPU row always reads as a failure while a signal generator is loaded.

### Variant A — `selftest_cpu_sig_gen` (Safe with SRAM `U11` fitted; `U12` empty)
Use this on any populated board where `U11` (IS61WV1288 SRAM) is already soldered and verified. It defines `SIG_GEN` + `SIG_GEN_CPU_ONLY` (`src/selftest_cpu_sig_gen.v`), holding `U11` deselected (`sram_ce = 1`, `sram_oe = 1`, `sram_we = 1`, `a16 = 0`, `sram_a12 = 0`) so `U11` stays Hi-Z on `D0–D7` while all 32 `U12` CPU socket pins are driven. **Only with `U12` empty.**

```powershell
powershell -ExecutionPolicy Bypass -File Code/RTL/tools/build.ps1 -Top selftest_cpu_sig_gen
python Tools/fpga_sram_load.py Release/SelfTest/selftest_cpu_sig_gen.fs COM49 1000000
```

### Variant B — `selftest_sig_gen` (ONLY with BOTH `U12` and `U11` empty)
Drives every `U12` CPU line **and** the five `U11` SRAM pads (`A16`, `SRAM_A12`, `CE#`, `OE#`, `WE#`). **Never load this when `U11` is fitted**: toggling `CE#`/`OE#` low causes `U11` to drive `D0–D7` against the FPGA.

```powershell
powershell -ExecutionPolicy Bypass -File Code/RTL/tools/build.ps1 -Top selftest_sig_gen
python Tools/fpga_sram_load.py Release/SelfTest/selftest_sig_gen.fs COM49 1000000
```

### Signal Generator Modes & Scope Frequencies
`SW_RESET` steps through 5 modes (shown live on HDMI):
- **`Mode 0` (default)**: **OFF** (all driven outputs tri-stated Hi-Z on boot for safety)
- **`Mode 1`**: Square waves (frequencies below)
- **`Mode 2`**: Walking `1` (50 ms/line, 1.6 s cycle across the 32 CPU lines)
- **`Mode 3`**: All driven lines HIGH (3.3 V)
- **`Mode 4`**: All driven lines LOW (0 V)

Mode 1 frequencies (Hz):
- **`A0–A7`**: `375k`, `188k`, `94k`, `47k`, `23k`, `12k`, `5.9k`, `2.9k`
- **`A8–A15`**: `338k`, `169k`, `84k`, `42k`, `21k`, `11k`, `5.3k`, `2.6k`
- **`D0–D7`**: `300k`, `150k`, `75k`, `37.5k`, `18.8k`, `9.4k`, `4.7k`, `2.3k`
- **Control**: `PHI2` `1 M`, `RWB` `500k`, `BE` `250k`, `RESB` `125k`, `RDY` `62.5k`, `IRQB` `31.3k`, `NMIB` `15.6k`, `SYNC` `7.8k`
- **`U11` SRAM pads (`selftest_sig_gen` only)**: `A16` `1.32k`, `SRAM_A12` `659`, `CE#` `330`, `OE#` `165`, `WE#` `82` (held idle/Hi-Z in `selftest_cpu_sig_gen`)

Simulation: `tb_cpu_siggen`.

---

## Step-by-Step Board Bring-Up Procedures & Unified Windows Tool

The standalone Windows launcher automates all bring-up procedures with built-in hardware safety prompts (zero Python required):

```powershell
Release\Q2e-Flasher.bat
```

### Recommended New-Board Bring-Up Sequence (e.g., Board 2)
1. **Jumper & Power Check**: Set **JP1 shunt on pins 1-2** (ESP32 JTAG path; ignore the swapped Rev 1 silkscreen — see `PROGRAMMING.md` §3). Connect USB-C and verify the CH340 COM port appears (e.g. `COM49`). Close any other serial monitor.
2. **Flash the Release Self-Test Bundle** (menu option `[6]`):
   - Flashes `Release/SelfTest/q2e_bundle_selftest.zip` via `Release/flash_bundle.exe` over USB-C.
3. **Verify 14.31818 MHz NTSC Clock (`Y_OSC1`), PLLs, DDR3, SRAM, and ESP32** (menu option `[7]`):
   - Resets the ESP32 and captures the full self-test log.
   - Confirm **`Y_OSC1 14M [PASS]`** (14.31818 MHz ±1.0 %, ~34,754 counts) and **`PLL Clocks [PASS]`** (Bus PLL 114.545 MHz + Pixel PLL 27/135 MHz locked).
   - Confirm **`SRAM [PASS]`**, **`DDR3 RAM [PASS]`**, **`HDMI Video [PASS]`**, and all ESP32 rows (**`ESP32 Chip ID`**, **`DS3231 RTC`**, **`Octal PSRAM`**, **`Mainboard SD`**, **`Wi-Fi & NTP`**, **`USB Host 5V`**).
   - If `U12` is empty, `65C02 CPU [FAIL] no reset vector fetch` is expected.
4. **Scope the Empty CPU Socket `U12`** (menu option `[8]` → `[1]` — deliberate SRAM load):
   - Confirm `U12` is empty (`EMPTY`). Loads `selftest_cpu_sig_gen.fs` to **SRAM only** (keeps `U11` SRAM deselected/Hi-Z).
   - Boots in **Mode 0 (OFF / Hi-Z)**; press `SW_RESET` once to enter **Mode 1 (Square Waves)** and probe `A0–A15`, `D0–D7`, and control pins against the table above; press `SW_RESET` to step through Modes 2–4.
   - *(Only use `[8]` → `[2]` `selftest_sig_gen` if BOTH `U12` and `U11` are unpopulated.)*
5. **Test Fitted 65C02 CPU**:
   - **Power off** the board (clears the volatile SRAM signal generator and restores the flash self-test), seat the W65C02S in `U12`, power back on, and run menu option `[7]`.
   - Confirm **`65C02 CPU [PASS]`** and `SELF-TEST COMPLETE: 13 PASS, 0 FAIL` (or 12 PASS + `SOM SD [SKIP]` if J2 is empty).
6. **Deploy Apple //e Firmware Bundle** (menu options `[2]` → `[4]`):
   - Select any Apple //e profile bundle (`Release/Bundles/q2e_bundle_<profile>.zip`) and flash over USB-C, then verify boot with `Tools/board_smoke.py`.
