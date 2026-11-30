# Quercetin //e 20K (Rev 1) — Release Images

All release binaries and the standalone Windows flasher live here:

| Want to… | Release File | How to Flash / Run |
| :--- | :--- | :--- |
| **Flash any bundle, run Self-Test, or troubleshoot (USB-C)** | `Q2e-Flasher.bat` (+ `flash_bundle.exe`) | Double-click **`Release\Q2e-Flasher.bat`** (Windows, zero Python required) |
| **Flash over Wi-Fi OTA / Browser** | `Bundles/q2e_bundle_<profile>.zip` | **Web UI** (Wi-Fi OTA) or **WebFlasher** (USB-C in Chrome/Edge) |
| **Verify release integrity** | `manifest.json` | Checked automatically by `Q2e-Flasher.bat` on startup (and `[U]` updates from GitHub) |

> **ROMs:** Apple //e bundles carry no copyrighted Apple ROMs. Place your dumps per [`Machine/ROMs/README.md`](../Machine/ROMs/README.md) (or beside the `.zip`); `Q2e-Flasher.bat` / WebFlasher / Web UI CRC-check each ROM against `Code/RTL/tools/roms.csv` and upload them to SPIFFS (`/spiffs/roms/`) for dynamic staging on boot.

---

## 1. Unified Windows Tool (`Release/Q2e-Flasher.bat`)

Double-click **`Release\Q2e-Flasher.bat`** for a zero-Python interactive menu:
- Auto-detects the USB-C COM port, verifies every bundle & `flash_bundle.exe` against `Release/manifest.json` CRCs, and probes the board's live SOM FPGA bitstream & ESP32 firmware without resetting.
- Flashes any Apple //e profile bundle or `q2e_bundle_selftest.zip` over USB-C via `Release/flash_bundle.exe`.
- Captures & summarizes the unattended Self-Test log (including `FPGA ID`/`USERCODE`, `SOM Flash ID`, and `ESP32 Chip ID`).
- Includes a dedicated sub-menu (`[8]`) for volatile SRAM-only troubleshooting & signal generators.
- Checks and downloads updated bundles directly from GitHub (`[U]`) with CRC32 verification.

---

## 2. Modular Machine Profile Bundles (`Release/Bundles/`)

Six read-only factory bundles ship in `Release/Bundles/`. All include **RamWorks III 16MB** (runtime selectable 64 KB–16 MB) and **No-Slot Clock (`nsc`)**:

| Bundle Archive | Profile | Active Expansion Cards | Default Boot Disk | Video Default |
| :--- | :--- | :--- | :--- | :--- |
| `q2e_bundle_core.zip` | `core` | Slot 6: Disk II | *(empty — Applesoft BASIC)* | Crisp (`off`, 0%) |
| `q2e_bundle_cpm.zip` | `cpm` | S1: Grappler+, S2: SSC, S5: Z-80 SoftCard, S6: Disk II, S7: ProDOS HD | `s6d1: CPM223MS.woz` | Crisp (`off`, 0%) |
| `q2e_bundle_diagnostic.zip` | `diagnostic` | S6: Disk II, S7: 1983 Diagnostic Card | *(empty — Diag ROM)* | Crisp (`off`, 0%) |
| `q2e_bundle_gaming.zip` | `gaming` | S4: Mockingboard C, S6: Disk II, S7: ProDOS HD | `s7d1: Total Replay v6.1.hdv` | Color TV + 50% scanlines |
| `q2e_bundle_gui.zip` | `gui` | S1: Grappler+, S2: SSC, S4: Apple Mouse, S6: Disk II, S7: ProDOS HD | `s7d1: geos.hdv` | White phosphor (`white`, 0%) |
| `q2e_bundle_pcpi.zip` | `pcpi` | S1: Grappler+, S2: SSC, S5: PCPI Appli-Card (6 MHz Z-80), S6: Disk II, S7: ProDOS HD | `s6d1: PCPI_CPM.woz` | Crisp (`off`, 0%) |

- Flashing a bundle resets machine settings and starting drives once to the profile's defaults (and displays a 5-second HDMI `FLASHING COMPLETE` screen) while preserving Wi-Fi, timezone, API auth/token, and splash preference.
- Custom profiles can be created in the **Web UI Profile Manager** or via `python Tools/slot_profile.py`.

---

## 3. Self-Test & Deliberate Troubleshooting Suite (`Release/SelfTest/`)

The unattended self-test ships as a standard bundle (`SelfTest/q2e_bundle_selftest.zip`) flashed via option `[6]` in `Release\Q2e-Flasher.bat`. Volatile SRAM-only troubleshooting bitstreams stay under the `[8]` sub-menu and require explicit safety confirmations:

| File | Target | Load To | Hardware State / Notes |
| :--- | :--- | :--- | :--- |
| `SelfTest/q2e_bundle_selftest.zip` | ESP32 + FPGA | **Flash** | Unified self-test bundle (`selftest.fs` + `selftest_esp32_merged.bin` + `selftest_esp32_app.bin`, 0 ROMs) |
| `SelfTest/selftest.fs` | FPGA (GW2A-18) | Flash | Full unattended self-test (`Y_OSC1 14M`, PLLs, DDR3, `SRAM U11`, `65C02 CPU`, HDMI, SPI, SOM SD) |
| `SelfTest/selftest_esp32_merged.bin` | ESP32-S3 (`0x0`) | Flash | Merged self-test firmware (`0x0` boot, `0x8000` part, `0xF000` otadata, `0x20000` app) |
| `SelfTest/selftest_esp32_app.bin` | ESP32-S3 (`0x20000`) | App | Application-only self-test binary |
| `SelfTest/selftest_cpu_sig_gen.fs` | FPGA (scope only) | **SRAM only** | 5-mode (`0`=OFF Hi-Z..`4`=LOW) CPU pad signal gen; holds `U11` Hi-Z. **`U12` MUST BE EMPTY** (`U11` fitted OK). |
| `SelfTest/selftest_sig_gen.fs` | FPGA (scope only) | **SRAM only** | 5-mode CPU + `U11` SRAM pad signal gen. **BOTH `U12` AND `U11` MUST BE EMPTY.** |
| `SelfTest/cpu_min.fs` | FPGA (debug) | **SRAM only** | Minimal 65C02 liveness check (normal firmware + `Code/RTL/tools/cpu_min_read.py`) |
| `SelfTest/sram_test.fs` | FPGA (debug) | **SRAM only** | Standalone `U11` 128K × 8 SRAM tester (normal firmware + `Code/RTL/tools/sram_test_run.py`) |

See [`Documents/Guides/TROUBLESHOOTING.md`](../Documents/Guides/TROUBLESHOOTING.md) and [`Documents/Guides/SELFTEST.md`](../Documents/Guides/SELFTEST.md) for safety warnings and scope frequency tables.
