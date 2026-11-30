# Quercetin //e 20K (Rev 1) — Hardware Warnings & Troubleshooting Guide

> [!CAUTION]
> **Read These Hardware Safety Warnings Before Powering, Flashing, or Probing the Board**
>
> 1. **Install the W65C02S CPU (`U12`) LAST**: If you are soldering the PLCC-44 CPU directly to the PCB (without a socket), **verify all 32 `U12` signals with `selftest_cpu_sig_gen.fs` FIRST** while `U12` is still empty. Once soldered down, you can never run the signal generator again.
> 2. **Power off before touching chips**: Always disconnect USB-C / power before soldering, inserting, or removing the **W65C02S CPU (`U12`)**, the **Tang Primer 20K SOM**, or any expansion/SD card.
> 3. **Rev 1 `JP1` silkscreen is swapped**: Place the `JP1` shunt on **pins 1–2 (GND side)** to connect the ESP32 JTAG bridge to the FPGA. Ignore the printed Rev 1 silkscreen labels.
> 4. **Never flash signal generators to SOM flash**: `selftest_cpu_sig_gen.fs` and `selftest_sig_gen.fs` drive CPU pads directly. Load them to **volatile FPGA SRAM ONLY** (never `--flash`) and **power-cycle the board** before soldering or fitting the 65C02 CPU.
> 5. **Signal-generator pad/socket interlocks**:
>    - `selftest_cpu_sig_gen.fs`: **`U12` (65C02 CPU) MUST BE EMPTY** (`U11` SRAM fitted is OK; `CE#`/`OE#`/`WE#` are held HIGH/Hi-Z).
>    - `selftest_sig_gen.fs`: **BOTH `U12` (CPU) AND `U11` (SRAM) MUST BE EMPTY**. Loading it with `U11` fitted causes bus contention on `D0–D7`.
> 6. **Do not interrupt flashing**: Never unplug power during ESP32 OTA or FPGA SOM flash writes.
> 7. **Self-Test has no Web UI**: Flashing `q2e_bundle_selftest.zip` replaces the Apple //e firmware with the unattended hardware self-test. To return to Apple //e afterwards, flash an Apple //e profile bundle over **USB-C** (WebFlasher or `Tools/flash_bundle.py --port`).

---

## Quick End-User Recovery

| Goal | Recommended Method |
|---|---|
| **Switch / re-flash an Apple //e profile** | Double-click **`Release\Q2e-Flasher.bat`** (USB-C, zero Python), **WebFlasher** (USB-C in Chrome/Edge), or **Web UI** → *Update* tab (Wi-Fi OTA) with `Release/Bundles/q2e_bundle_<profile>.zip`. |
| **Run full hardware self-test (Windows)** | Double-click **`Release\Q2e-Flasher.bat`** → **`[6]`** (flash Self-Test) / **`[7]`** (capture log) / **`[8]`** (deliberate SRAM troubleshooting sub-menu). Zero Python required. |
| **Return from Self-Test to Apple //e** | Run **`Release\Q2e-Flasher.bat`** → `[2]` select Apple //e profile → `[4]` flash over **USB-C** (or WebFlasher in Chrome/Edge). |
| **Reset runtime settings & drives to profile defaults** | Web UI → *Config* → **Reset Settings**, or serial console: `config reset all`. |

---

## Symptom-by-Symptom Troubleshooting

### 1. No HDMI Output / Black Screen
- **Check power & `FPGA_DONE`**: Ensure USB-C supplies clean 5 V and the Tang Primer 20K SOM is seated firmly in the SO-DIMM slot.
- **Check monitor compatibility**: Quercetin //e outputs **720×480p60** (CEA-861). Some displays take 2–3 seconds to lock after power-on.
- **Verify FPGA is programmed**: Run `Release\Q2e-Flasher.bat` (auto-probes live `SOM FPGA` & `ESP32 FW` on startup, or use `[7]` if running Self-Test) or check serial console (`115200` baud) for `FPGA_DONE=1` and `HPD HIGH`.

### 2. Board Stops on Splash / Missing or Invalid ROMs
- **Why**: Apple //e ROMs are copyrighted and **never** included inside `.zip` bundles.
- **Fix**: Place your ROM dumps in `Machine/ROMs/` (or in the same folder as the `.zip` bundle) and re-flash via WebFlasher / Web UI / `flash_bundle.py`. Each ROM is CRC32-verified against `Code/RTL/tools/roms.csv` before upload to `/spiffs/roms/`.

### 3. Boot Disk Shows Red `(MISSING)` on Splash or Drops to Applesoft BASIC `]`
- **Why**: Either no MicroSD card is mounted in `J_SD1` (the HDMI boot splash displays **`NO SD CARD (J_SD1)`** in orange for 5 seconds), or the profile's starting disk (e.g., `CPM223MS.woz` for `cpm`, `geos.hdv` for `gui`, `Total Replay v6.1.hdv` for `gaming`, `pcpiboot.woz` for `pcpi`) was not found in `/sdcard/Disks/`.
- **Fix**:
  - Confirm the MicroSD card is seated in mainboard socket `J_SD1` (FAT32) and the disk image exists in `/sdcard/Disks/`.
  - Upload or mount any disk via the **Web UI → Disks** tab.
  - Note: Missing disks are non-fatal — the board stays healthy and boots to Applesoft BASIC `]`.

### 4. USB-C FPGA Flash or SRAM Load Fails (`FPGA_FLASH FAIL` / Timeout)
1. **Check `JP1`**: Shunt must be on **pins 1–2 (GND side)** (ignore swapped Rev 1 silkscreen).
2. **Close other serial monitors**: Only one program can hold the COM port (close PuTTY, PlatformIO monitor, Arduino IDE, or WebFlasher tabs).
3. **Use `1000000` baud**: `1 Mbaud` is the reliable default across all Rev 1 boards (`2 Mbaud` can drop bytes on some USB-C cables/hubs).
4. **Try a direct USB port & shorter cable**: Avoid unpowered USB hubs.

### 5. Web UI Unreachable / Wi-Fi Not Connecting / HTTP 401
- **Find the IP**: Check the bottom of the HDMI boot splash screen or connect at `115200` baud over USB-C and run `status` / `wifi`.
- **Fallback AP & Captive Portal**: If no Wi-Fi is saved or the saved network is unreachable, Copper raises SoftAP **`Apple2e-Q20K`** (`192.168.4.1`) and shows its QR code and password on the HDMI splash screen. Scanning the QR code joins the AP and automatically opens the **`/setup`** captive portal to select your Wi-Fi network.
- **HTTP 401 Unauthorized**: If API token authentication is enabled, enter your token in the Web UI (or pass `--token <token>` to CLI tools). The USB-C serial console is always exempt from token auth.

### 6. `65C02 CPU [FAIL]` in Self-Test (or Board Stuck with `RESB=0`)
- **If `U12` is empty**: `65C02 CPU [FAIL] no reset vector fetch` is expected.
- **If `U12` is fitted**:
  1. Power off and check `U12` pin 1 orientation and seating in the PLCC-44 socket.
  2. With normal Apple //e firmware running, run **`Q2e-Flasher.bat` → `[8]` → `[4]` (`cpu_min.fs`, deliberate SRAM load)** to check if the CPU fetches reset vectors (`$FFFC`) and toggles `SYNC`/`A0–A15` or is frozen (`IRQB`/`RDY`/`NMIB`/`BE` stuck low).
  3. To scope every CPU socket pin: **power off, remove `U12`**, power on, and run **`Q2e-Flasher.bat` → `[8]` → `[1]` (`selftest_cpu_sig_gen.fs`, deliberate SRAM load)**.
     - Boots safely in **Mode 0 (OFF / Hi-Z)** — press **`SW_RESET` once** to enter **Mode 1 (Square Waves)** and probe `A0–A15`, `D0–D7`, `PHI2`, `RWB`, `BE`, `RESB`, `RDY`, `IRQB`, `NMIB`, `SYNC`.

### 7. `SRAM U11 [FAIL]` in Self-Test
- With normal Apple //e firmware running, run **`Q2e-Flasher.bat` → `[8]` → `[3]` (`sram_test.fs`)** or `python Code/RTL/tools/sram_test_run.py COM49`.
- It parks the 65C02 (`BE=0, RESB=0, PHI2=0`), sweeps all 128 KB (`IS61WV1288`), and prints the **exact failing physical address**, expected vs actual byte, and **per-bit error tally (`D7..D0`)** so you can inspect the exact solder joint.

### 8. `Y_OSC1 14M [FAIL]` or `PLL Clocks [FAIL]`
- `Y_OSC1` is the 14.31818 MHz NTSC master clock oscillator measured against the SOM's 27 MHz reference (expected `34,754 ± 1%` counts).
- Check 3.3 V rail at `Y_OSC1`, oscillator orientation, and solder joints on `Y_OSC1` and series resistor.

### 9. `DDR3 RAM [FAIL]`
- Power off, reseat the Tang Primer 20K SO-DIMM module firmly, and re-run Self-Test.
- Verify the 5 V USB-C supply does not sag under load (use a 5 V / 2 A+ port or adapter).

### 10. Settings / Drives Reset or Won't Persist
- **Expected behavior**:
  - **Normal reboot / power cycle**: All your runtime edits (`video`, `scanlines`, `speed`, `ramworks`, mounted/unmounted drives) **always persist**.
  - **Flashing a new profile bundle**: Resets machine settings and starting drives once to the newly flashed profile's defaults (and displays a 5-second HDMI `FLASHING COMPLETE` screen), while preserving Wi-Fi, timezone, API auth/token, and splash preference.
- To restore defaults manually at any time: Web UI → *Config* → **Reset Settings**, or serial `config reset` (`config reset all` to also restore starting drives).

---

## Further Reference
- [Documents/Guides/SELFTEST.md](SELFTEST.md) — Detailed self-test architecture, SPI link protocol, and scope frequency table.
- [Documents/Guides/PROGRAMMING.md](PROGRAMMING.md) — Image/firmware pairing rules and JTAG/serial flashing internals.
- [Documents/Guides/BUILDING.md](BUILDING.md) — Full developer build guide (Gowin EDA + PlatformIO + React Web UI).
