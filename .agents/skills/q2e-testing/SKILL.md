---
name: q2e-testing
description: >-
  How to run hardware bring-up, self-tests, signal-generator scoping, and bench regression tests on
  Quercetin //e 20K Rev 1 boards (including new boards like Board 2). Use whenever testing clocks
  (14.31818 MHz NTSC master clock Y_OSC1, PLLs), DDR3, SRAM U11, the 65C02 CPU socket U12,
  scoping pins with selftest_cpu_sig_gen / selftest_sig_gen, flashing Release/SelfTest/, running
  Release/Q2e-Flasher.bat, or running bench smoke/regression tests.
---

# Testing & Bringing Up a Quercetin //e 20K Rev 1 Board

Source of truth for test details and interpretation:
- `Documents/Guides/SELFTEST.md` — unattended self-test rows, signal generator modes/frequencies, bring-up steps
- `Documents/Guides/PROGRAMMING.md` §1.1 — image/firmware pairing table and serial auto-reset rules
- `Release/README.md` — `Release/SelfTest/` prebuilt artifacts and `Release/Bundles/` profiles

## Hardware Safety Gates (Check Before Loading Anything)

1. **JP1 shunt on pins 1-2** (ESP32 JTAG path; ignore the swapped Rev 1 silkscreen).
2. **Before `selftest_cpu_sig_gen`**: User MUST confirm **`U12` (65C02 CPU) is removed**. Safe when `U11` SRAM is fitted (`CE#=OE#=WE#=1` keeps `U11` Hi-Z). **SRAM only, never `--flash`.**
3. **Before `selftest_sig_gen`**: User MUST confirm **BOTH `U12` (CPU) AND `U11` (SRAM) are empty**. Loading it with `U11` fitted causes bus contention on `D0–D7`. **SRAM only, never `--flash`.**
4. **Serial port hygiene**: Close any serial monitor before transfers. For SRAM-only tests, every tool must set `dtr = rts = False` *before* `open()` — asserting RTS/DTR resets the ESP32 and reloads the FPGA from flash, wiping the SRAM image.
5. **Use `1000000` baud** with `Tools/fpga_sram_load.py` (reliable across all Rev 1 boards for both SRAM and `--flash`).

## Prebuilt Self-Test Suite (`Release/SelfTest/`)

All test bitstreams and merged ESP32 self-test firmware are prebuilt in `Release/SelfTest/`:

| File | Load To | Hardware State | Purpose |
| :--- | :--- | :--- | :--- |
| `Release/SelfTest/q2e_bundle_selftest.zip` | Flash | CPU fitted or empty | Unified self-test bundle (`Tools/flash_bundle.py --profile selftest --port COM49`) |
| `Release/SelfTest/selftest.fs` | Flash | CPU fitted or empty | Full self-test (`Y_OSC1 14M`, PLLs, DDR3, `SRAM U11`, `65C02 CPU`, HDMI, SPI, SOM SD) |
| `Release/SelfTest/selftest_esp32_merged.bin` | Flash (`0x0`) | Any | Merged ESP32-S3 self-test firmware (`esp32-s3-wroom-1-n16r8-selftest`) |
| `Release/SelfTest/selftest_cpu_sig_gen.fs` | **SRAM only** | **`U12` empty**, `U11` fitted OK | Scope all 32 `U12` CPU socket lines with `U11` held Hi-Z |
| `Release/SelfTest/selftest_sig_gen.fs` | **SRAM only** | **`U12` & `U11` BOTH empty** | Scope all 32 `U12` CPU lines + 5 `U11` SRAM pads |
| `Release/SelfTest/cpu_min.fs` | **SRAM only** | CPU fitted (+ normal FW) | Check if 65C02 is running or frozen (`Code/RTL/tools/cpu_min_read.py`) |
| `Release/SelfTest/sram_test.fs` | **SRAM only** | `U11` fitted | Standalone IS61WV1288 128K x 8 SRAM tester |

Rebuild all prebuilt artifacts in one step:
```powershell
C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -ExecutionPolicy Bypass -File Tools/build_selftest_all.ps1
```

## Unified Windows Flasher & Self-Test Menu (Recommended for Bench Use)

```powershell
Release\Q2e-Flasher.bat
```

Zero-Python launcher (`Release\flash_bundle.exe` + PowerShell): auto-detects the COM port, verifies `Release/manifest.json` CRCs, probes live `SOM FPGA` + `ESP32 FW`, flashes Apple //e or Self-Test bundles (`[4]` / `[6]`), captures & summarizes self-test logs (`[7]`), enforces `EMPTY` / `BOTH EMPTY` safety confirmations in the `[8]` SRAM troubleshooting sub-menu, and updates bundles from GitHub (`[U]`).

## Core Testing Procedures

### 1. Verify 14.31818 MHz NTSC Clock (`Y_OSC1`), PLLs, DDR3, SRAM, and ESP32
1. Flash the self-test bundle (same method as Apple //e profiles):
   ```powershell
   C:\Users\teren\.platformio\penv\Scripts\python.exe Tools/flash_bundle.py --bundle Release/SelfTest/q2e_bundle_selftest.zip --port COM49
   ```
2. Reset the ESP32 cleanly (pulse RTS) and capture ~30 s of serial output (or use `Release\Q2e-Flasher.bat` option `[7]`).
3. Key pass criteria:
   - `FPGA ID [PASS]`: `JTAG IDCODE 0x0000081B`
   - `Y_OSC1 14M [PASS]`: `14.31818 MHz Apple master clock within +-1.0 % (34,754 counts)`
   - `PLL Clocks [PASS]`: `Bus PLL 114.545 MHz LOCKED, Pixel PLL 27/135 MHz LOCKED`
   - `DDR3 RAM [PASS]`, `SRAM U11 [PASS]`, `HDMI Video [PASS]`
   - `65C02 CPU [PASS]` (if `U12` is empty, `[FAIL] no reset vector fetch` is expected)
   - ESP32: `DS3231 RTC`, `Octal PSRAM`, `Mainboard SD`, `Wi-Fi & NTP`, `USB Host 5V` all `[PASS]`

### 2. Scope the CPU Socket `U12` (`selftest_cpu_sig_gen`)
Only after user confirms `U12` is empty:
```powershell
C:\Users\teren\.platformio\penv\Scripts\python.exe Tools/fpga_sram_load.py Release/SelfTest/selftest_cpu_sig_gen.fs COM49 1000000
```
`SW_RESET` steps 5 modes (shown live on HDMI): `0` **OFF (Hi-Z safety default)**, `1` square waves, `2` walking 1 (50 ms/line), `3` all HIGH (3.3 V), `4` all LOW (0 V).
Mode 1 frequencies (Hz):
- `A0–A7`: `375k, 188k, 94k, 47k, 23k, 12k, 5.9k, 2.9k`
- `A8–A15`: `338k, 169k, 84k, 42k, 21k, 11k, 5.3k, 2.6k`
- `D0–D7`: `300k, 150k, 75k, 37.5k, 18.8k, 9.4k, 4.7k, 2.3k`
- Control: `PHI2 1M, RWB 500k, BE 250k, RESB 125k, RDY 62.5k, IRQB 31.3k, NMIB 15.6k, SYNC 7.8k`

Power-cycle the board before fitting the 65C02 CPU (clears the volatile SRAM image and restores flash).

### 3. Post-Flash Apple //e Bench Verification
After flashing a normal Apple //e bundle (`Tools/flash_bundle.py`):
- **SSOT check**: `C:\Users\teren\.platformio\penv\Scripts\python.exe Tools/check_ssot.py`
- **Smoke test**: `C:\Users\teren\.platformio\penv\Scripts\python.exe Tools/board_smoke.py COM49 [--expect-drives s6d1,...]`
- **Reset contract**: `C:\Users\teren\.platformio\penv\Scripts\python.exe Tools/reset_matrix.py COM49 <ip>`
- **API parity**: `C:\Users\teren\.platformio\penv\Scripts\python.exe Tools/test_api.py COM49 <ip>`
