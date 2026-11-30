# Quercetin //e 20K (Q2e)

An authentic, expanded **Apple //e** computer built around a real physical **WDC W65C02S** microprocessor, a **Tang Primer 20K** FPGA (Silicon), an **ESP32-S3** companion (Copper), 720×480p60 HDMI video, MicroSD virtual drives, and a built-in **Web UI**.

### Key Features
- **Real 65C02 CPU**: Runs a physical W65C02S at authentic 1.023 MHz (plus 3.58 / 7.16 MHz turbo).
- **Expanded Apple //e**: 16 MB RamWorks III (runtime selectable 64 KB–16 MB), No-Slot Clock, 6 authentic video modes over HDMI, and modular Slots 1–7 (Disk II, ProDOS HD, Mockingboard C, Apple Mouse, Z-80 SoftCard, SSC, Grappler+, 1983 Diagnostic Card).
- **Web UI & Browser Flashing**: Mount floppy (`.woz`, `.dsk`) and hard disk (`.hdv`, `.2mg`, `.po`) images, type/use mouse, switch machine profiles over Wi-Fi OTA, or flash over USB-C in Chrome/Edge with **WebFlasher**.

---

## Hardware Warnings (Read First)

> [!CAUTION]
> - **Install the W65C02S CPU (`U12`) LAST**: If soldering the PLCC-44 CPU directly to the board without a socket, run the signal-generator check (`selftest_cpu_sig_gen.fs`) **before soldering `U12`**. Once `U12` is soldered down, the CPU signal generator can never be run.
> - **Power off** before soldering, inserting, or removing `U12`, the Tang Primer 20K SOM, or SD cards.
> - **Rev 1 `JP1` silkscreen is swapped**: Place the `JP1` shunt on **pins 1–2 (GND side)** for all USB-C FPGA loads.
> - **Never flash signal generators** to SOM flash — load to **volatile SRAM only**, then power-cycle before fitting `U12`.

Full safety rules & symptom-by-symptom fixes: **[Hardware Warnings & Troubleshooting Guide](Documents/Guides/TROUBLESHOOTING.md)**.

---

## Building the Project

1. **Order the PCB (Fully or Partially Assembled)**
   - Upload [`Hardware/mainboard/jlcpcb_fab/Q2e_Mainboard_Gerbers.zip`](Hardware/mainboard/jlcpcb_fab/Q2e_Mainboard_Gerbers.zip) with [`bom_jlcpcb.csv`](Hardware/mainboard/jlcpcb_fab/bom_jlcpcb.csv) and [`cpl_jlcpcb.csv`](Hardware/mainboard/jlcpcb_fab/cpl_jlcpcb.csv) for full/partial PCBA, or hand-assemble from [`Hardware/BOM.md`](Hardware/BOM.md) and [`Hardware/mainboard/bom/`](Hardware/mainboard/bom).
   - Core parts: **Tang Primer 20K** SO-DIMM (`GW2A-LV18`), **WDC W65C02S** (PLCC-44), and **ESP32-S3-WROOM-1-N16R8**.
2. **Assemble with the Interactive BOM (`ibom.html`)**
   - Open **[`Hardware/mainboard/kicad/bom/ibom.html`](Hardware/mainboard/kicad/bom/ibom.html)** in any browser for interactive component placement and pin-1 orientation.
   - **Leave `U12` (W65C02S CPU) unpopulated until Step 4.**
3. **3D-Print the Enclosure (Optional)**
   - Compact one-piece rear-audio case in [`Hardware/enclosure/rear_audio/compact/`](Hardware/enclosure/rear_audio/compact/README.md) (fasteners in [`Hardware/MECHANICAL_BOM.md`](Hardware/MECHANICAL_BOM.md)).
4. **Test the Board & Install the CPU (`U12`)**
   - Set **`JP1` to pins 1–2 (GND side)** and connect USB-C.
   - Double-click **`Release\Q2e-Flasher.bat`** (standalone Windows tool — zero Python required, uses `Release\flash_bundle.exe`) → **`[6]` Flash Self-Test Bundle** & **`[7]` Run & Capture Self-Test Log** to verify clocks (`Y_OSC1 14M`), PLLs, DDR3, SRAM `U11`, HDMI, SPI, SD, RTC, PSRAM, Wi-Fi, USB 5V, `SOM Flash ID`, and `ESP32 Chip ID` *(with `U12` empty, `65C02 CPU [FAIL]` is expected)*.
   - **Before soldering `U12` directly to the PCB**: run **`Q2e-Flasher.bat` → `[8]` (SRAM Troubleshooting sub-menu) → `[1]` (`selftest_cpu_sig_gen.fs`)**, press `SW_RESET` once for **Mode 1 (Square Waves)**, and probe all 32 `U12` pads to confirm every line is clean.
   - **Power off**, solder `U12`, power back on, and re-run Self-Test (`[7]`) to confirm **`65C02 CPU [PASS]`**.
5. **Supply Apple //e ROMs & Flash a Profile**
   - Place your Apple //e ROM dumps per [`Machine/ROMs/README.md`](Machine/ROMs/README.md) *(ROMs are copyrighted and not included in bundles)*.
   - Flash any bundle from [`Release/Bundles/`](Release/Bundles) over USB-C using **`Release\Q2e-Flasher.bat`** (`[2]` select profile → `[4]` flash) or **WebFlasher** (Chrome/Edge).
   - On first boot with no saved Wi-Fi, scan the HDMI splash QR code to join **`Apple2e-Q20K`** — the captive portal (`/setup`) opens automatically to configure your Wi-Fi network.
   - Once connected, use the **Web UI** over Wi-Fi to mount disks, change video/speed/RAM settings, or switch profiles via OTA. *(Press `[U]` in `Q2e-Flasher.bat` anytime to pull updated bundles from GitHub with CRC32 verification against `Release/manifest.json`.)*

---

## Machine Profiles (`Release/Bundles/`)

Six ready-to-flash profiles ship in [`Release/Bundles/`](Release/Bundles) (all include 16 MB RamWorks III and No-Slot Clock):

| Profile | Expansion Cards | Default Boot Disk | Video Default |
| :--- | :--- | :--- | :--- |
| **`core`** | Disk II (S6) | *(empty — Applesoft BASIC)* | Crisp |
| **`cpm`** | Grappler+ (S1), SSC (S2), Z-80 SoftCard (S5), Disk II (S6), ProDOS HD (S7) | `s6d1: CPM223MS.woz` | Crisp |
| **`diagnostic`** | Disk II (S6), 1983 Diagnostic Card (S7) | *(empty — Diag ROM)* | Crisp |
| **`gaming`** | Mockingboard C (S4), Disk II (S6), ProDOS HD (S7) | `s7d1: Total Replay v6.1.hdv` | Color TV + 50% scanlines |
| **`gui`** | Grappler+ (S1), SSC (S2), Apple Mouse (S4), Disk II (S6), ProDOS HD (S7) | `s7d1: geos.hdv` | White phosphor |
| **`pcpi`** | Grappler+ (S1), SSC (S2), PCPI Appli-Card 6 MHz Z-80 + 64 KB RAM (S5), Disk II (S6), ProDOS HD (S7) | `s6d1: pcpiboot.woz` | Crisp |

- **Switching profiles**: Upload a `.zip` bundle in the Web UI **Update** tab (Wi-Fi OTA) or via **WebFlasher** (USB-C).
- **Custom profiles**: Create custom slot/setting/drive profiles in the Web UI **Profile Manager** (or CLI `Tools/slot_profile.py`).

---

## Repository Map & Recommended Reading

| Folder | What's Inside |
| :--- | :--- |
| [**Hardware/**](Hardware) | KiCad 10 schematics/PCB, JLCPCB Gerbers & PCBA files, [`ibom.html`](Hardware/mainboard/kicad/bom/ibom.html), [`BOM.md`](Hardware/BOM.md), and 3D enclosures |
| [**Release/**](Release/README.md) | Ready-to-flash profile bundles (`Bundles/`), Self-Test suite (`SelfTest/`), CRC manifest (`manifest.json`), and unified zero-Python Windows flasher (`Q2e-Flasher.bat`) |
| [**Machine/**](Machine) | Factory profile JSONs (`Profiles/`), ROM drop-zone guide (`ROMs/README.md`), and disk folder (`Disks/`) |
| [**Code/**](Code) | FPGA Verilog (`RTL/`), ESP32-S3 firmware (`Firmware/`), React 19 Web UI (`Web/`), and WebFlasher (`WebFlasher/`) |
| [**Documents/**](Documents/README.md) | Guides, troubleshooting, and full PRD chapters (`00`–`18`) |
| [**Tools/**](Tools/README.md) | Developer build, bundle, flashing, and verification scripts |

**Where to read next:**
- **End Users & Builders**: [`TROUBLESHOOTING.md`](Documents/Guides/TROUBLESHOOTING.md) → [`SELFTEST.md`](Documents/Guides/SELFTEST.md) → [`Release/README.md`](Release/README.md)
- **Developers**: [`BUILDING.md`](Documents/Guides/BUILDING.md) → [`PROGRAMMING.md`](Documents/Guides/PROGRAMMING.md) → [`Documents/README.md`](Documents/README.md)

---

## License

MIT License. Copyright (c) 2026 Terence Ang (motionfxdesign — [www.terenceang.com](https://www.terenceang.com)). See [LICENSE](LICENSE).
