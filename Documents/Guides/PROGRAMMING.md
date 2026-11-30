# Programming & JTAG Troubleshooting (Rev1 mainboard)

How to load the FPGA (Silicon) and the ESP32 (Copper) on the Rev1 board, and how to find the fault
when it does not work. It collects in one place what is spread over PRD 4.2, PRD 13, `BOM.md`,
`Hardware/mainboard/README.md` and the firmware. **PRD 4.2 is the source of truth for the design**;
the net and pin facts below were read from the Rev1 schematic netlist (`kicad-cli sch export
netlist`, 2026-10-30) and the PCB file. If this page and the PRD disagree, check the schematic and
fix whichever is wrong.

Contents:
1. [Quick reference](#1-quick-reference), including [which image for which job](#11-which-image-for-which-job)
2. [Programming Workflows: Developer Flow vs. User Flow](#2-programming-workflows-developer-flow-vs-user-flow)
3. [JP1 selector (and the Rev1 silkscreen error)](#3-jp1-jtag-source-selector)
4. [Path A: Gowin cable on J5](#4-path-a-gowin-usb-cable-on-j5)
5. [Path B: cable on the SOM's own J1](#5-path-b-cable-on-the-soms-own-j1)
6. [Path C: ESP32 over JTAG (OTA)](#6-path-c-esp32-over-jtag-ota)
7. [ESP32 firmware flashing](#7-esp32-firmware-flashing)
8. [Circuit reference](#8-circuit-reference)
9. [Troubleshooting](#9-troubleshooting)
10. [Known gaps and doc discrepancies](#10-known-gaps-and-doc-discrepancies)

---

## 1. Quick reference

| I want to... | Tool | JP1 shunt | Notes |
| :--- | :--- | :--- | :--- |
| Load a bitstream into FPGA SRAM (test, lost at power-off) | Gowin cable on `J5` | **2-3** or none | Board powered first |
| Write the bitstream to the SOM flash (permanent) | Gowin cable on `J5` | **2-3** or none | FPGA boots from flash |
| Same, with the cable on the SOM | Gowin cable on SOM `J1` | **2-3** or none (never 1-2) | J1 is not switched by JP1 |
| Let the ESP32 talk to the FPGA JTAG (IDCODE test, future OTA) | ESP32 firmware | **1-2** | Cable may stay plugged into J5 |
| Load a bitstream into FPGA SRAM from the SD card (test, lost at power-off) | ESP32 firmware, `.fs` in `/fpga/sram/` | **1-2** | Section 5.4; ~5 s at the next boot, then the file moves to `/fpga/sram/loaded/` |
| Load a bitstream into FPGA SRAM from the PC over USB serial (test, lost at power-off) | `python Tools/fpga_sram_load.py <file.fs> <COMx>` | **1-2** | Section 5.5; ~7 s, no card, no cable |
| Write a bitstream into the SOM flash from the PC over USB serial (persistent) | `python Tools/fpga_sram_load.py <file.fs> <COMx> --flash` | **1-2** | Section 5.6; ~16 s, erase + program + verify + reboot |
| Install the unattended self-test | `--flash` with `Release/selftest_fpga_2026-11-01.fs`, plus the self-test firmware | **1-2** | Section 1.1, `SELFTEST.md` |
| Flash the ESP32 firmware | USB-C (CH340C) + `pio run -t upload` | any | Independent of JTAG |

| Item | Value |
| :--- | :--- |
| FPGA | Gowin GW2A-LV18PG256C8/I7 (Gowin Programmer device `GW2A-18C`) |
| Expected JTAG IDCODE | `0x0000081B` (`FPGA_JTAG_IDCODE_GW2A18`, `Code/Firmware/src/fpga_jtag.h`) |
| Bitstream | `Code/RTL/impl/pnr/<image>.fs`, built by `powershell -File Code/RTL/tools/build.ps1 [-Top <image>]`; images in section 1.1 |
| Bitstream size | about 1.8 MB (PRD 13). Measured `som_test.fs`: 4.6 MB file (ASCII `0`/`1`), 4,617,424 bits |
| FPGA boot source | the SOM's SPI flash, always (no SRAM load at boot) |
| JTAG I/O level | 3.3 V (`+3V3_FPGA`, made by the SOM's own buck) |

## 1.1 Which image for which job

Rev 1 only. Each job needs the right FPGA image **and** the right ESP32 firmware. They talk over SPI,
so a mismatch looks like a fault.

| Job | FPGA image | ESP32 firmware | `U12` CPU | Load to | Read the result |
| :--- | :--- | :--- | :--- | :--- | :--- |
| Run the Apple //e (by profile) | Profile bundle `Release/Bundles/q2e_bundle_<profile>.zip` | Included in bundle | Fitted | Flash | HDMI; Web UI or serial console |
| Run the Apple //e with debugger | Custom profile with `"debugger": true` | `esp32-s3-wroom-1-n16r8-developer` | Fitted | Flash | HDMI; Web UI debugger pane or serial console |
| Check hardware with Diagnostic Card | `Release/Bundles/q2e_bundle_diagnostic.zip` | Included in bundle | Fitted | Flash | HDMI diagnostics console |
| Check the whole board (self-test) | `Release/SelfTest/q2e_bundle_selftest.zip` | Included in bundle | Fitted or empty | Flash | HDMI console or `Release\Q2e-Flasher.bat` (`[7]`) |
| Is the CPU running, or frozen? | `Release/SelfTest/cpu_min.fs` | Normal, required | Fitted | SRAM only | `python Code/RTL/tools/cpu_min_read.py` (or `Q2e-Flasher.bat` `[8]` → `[4]`) |
| Standalone U11 SRAM check | `Release/SelfTest/sram_test.fs` | Normal, required | Fitted or empty | SRAM only | `python Code/RTL/tools/sram_test_run.py` (or `Q2e-Flasher.bat` `[8]` → `[3]`) |
| Scope the CPU pads (`U11` SRAM fitted) | `Release/SelfTest/selftest_cpu_sig_gen.fs` (holds `U11` Hi-Z) | Either | **Empty** (`U11` fitted OK) | SRAM only | Scope or meter; `SW_RESET` steps Modes 0–4 (`SELFTEST.md`) |
| Scope the CPU pads and SRAM pads | `Release/SelfTest/selftest_sig_gen.fs` | Either | **Empty, and `U11` empty** | SRAM only | Scope or meter; `SW_RESET` steps Modes 0–4 (`SELFTEST.md`) |

### Machine Profile Bundles & One-Step Flashing:
Machine profiles (`core`, `cpm`, `diagnostic`, `gaming`, `gui`, `pcpi`; `core` is the default) are packaged as unified bundles in `Release/Bundles/`:
```powershell
# Apply profile and build:
python Tools/apply_profile.py --profile gui
powershell -File Code/RTL/tools/build.ps1 -Top q2e
pio run -d Code/Firmware -e esp32-s3-wroom-1-n16r8

# Package into a bundle:
python Tools/bundle.py package --profile gui

# One-step flashing of FPGA bitstream + ESP32 merged firmware + ROMs:
python Tools/flash_bundle.py --profile gui --port COM49
```

Load an image with `python Tools/fpga_sram_load.py <file.fs> COM49`, adding `--flash` for
flash (JP1 on 1-2). A power cycle or an ESP32 restart returns the FPGA to the flash image. A fresh SRAM
image of q2e also holds the CPU in reset until Copper releases it: the firmware notices the held CPU
(~4 s, no boot in progress), restarts itself, re-mounts `A2CONFIG.TXT` and releases the CPU as a cold
start, so an SRAM load boots the mounted disk by itself (`Documents/Guides/BOOT_SEQUENCE.md`). Build with
`powershell -File Code/RTL/tools/build.ps1 -Top <image>`, which writes `Code/RTL/impl/pnr/<image>.fs`.

> **Opening the serial port can reset the board.** The CH340C's RTS and DTR drive the
> ESP32's EN and GPIO0 (the auto-reset circuit), and most programs assert them when they open
> a port: PuTTY, the Arduino monitor, `pio device monitor`, and pyserial's
> `serial.Serial(port, baud)`. That restarts the ESP32, and its boot reconfigures the FPGA from
> flash, so an SRAM-only image is lost without a word. For an SRAM-only test, keep this order:
> 1. Every script sets `dtr = rts = False` *before* `open()`: `ser = serial.Serial();
>    ser.port = ...; ser.dtr = ser.rts = False; ser.open()`, as `fpga_sram_load.py` and
>    `Tools/board_smoke.py` do. Setting them after `open()` is too late: the pulse has happened.
> 2. Load with `fpga_sram_load.py` (no `--flash`), and let the firmware release the CPU itself
>    (about 4 s; its own restart keeps the SRAM image).
> 3. Test over the same kind of connection. Don't open a terminal or monitor that toggles RTS,
>    and don't use `pio ... -t upload`, which resets the ESP32 by design.
> 4. Check the new image is really running (a ROM byte, a version, a debug value) before
>    believing a result.
>
> If the test needs a real ESP32 restart, flash the image instead (`--flash`).

ESP32 firmware:

- **Normal (release, `rev1`):** `pio run -e esp32-s3-wroom-1-n16r8 -t upload --upload-port COM49` in `Code/Firmware`
  (`SELFTEST 0` in `main.c`).
- **Developer (`rev1-developer`):** `pio run -e esp32-s3-wroom-1-n16r8-developer -t upload --upload-port COM49`.
- **Self-test:** `python Tools/flash_bundle.py --profile selftest --port COM49` (or `Release\Q2e-Flasher.bat` → `[6]`). To build your own, use `pio run -d Code/Firmware -e esp32-s3-wroom-1-n16r8-selftest`.

Both firmwares include the serial loader, so changing FPGA image never needs a firmware change first.

What goes wrong:

- **`selftest` with the normal firmware** stops at `Waiting for Copper (ESP32)`. The FPGA isn't stuck: the
  self-test firmware paints the result rows.
- **`cpu_min` with the self-test firmware** gives no reading, as `cpu_min_read.py` needs the normal firmware.
- **`selftest_sig_gen` with a CPU fitted** fights the CPU's A, D, RWB and SYNC outputs. It also drives the `U11`
  pads, so never use it with the SRAM fitted. Its CPU row always reads as a failure, because no CPU test runs.
- **The `selftest` CPU test runs once per FPGA configure**, so repeat readings may be one result.
- **A rebuilt `selftest` no longer matches the release file**, as `spi_frame.v` has changed since. The release
  file is the one proven on this board, so use it to judge hardware.

---

## 2. Programming Workflows: Developer Flow vs. User Flow

The Quercetin //e system features two distinct programming workflows tailored respectively for daily development/engineering iteration and turnkey user/end-operator usage.

```mermaid
flowchart TD
    subgraph DEV["Developer Flow (Fast Iteration & Debugging)"]
        D1["Edit RTL or Firmware Source"] --> D2{"Target Domain"}
        D2 -->|"RTL (FPGA)"| D3["Build bitstream<br/>build.ps1 -Top q2e"]
        D2 -->|"Firmware (ESP32)"| D4["Compile & Flash<br/>pio run -t upload"]
        D3 --> D5{"Debug Mode"}
        D5 -->|"Rapid SRAM Test (~7s)"| D6["Serial SRAM Stream<br/>fpga_sram_load.py (JP1: 1-2)"]
        D5 -->|"Hardware Logic Analyzer"| D7["Gowin Cable on J5/J1<br/>GAO / Gowin Programmer (JP1: 2-3)"]
        D6 --> D8["Run Automated Smoke Test<br/>board_smoke.py"]
        D4 --> D8
        D8 --> D9["Package Release Bundle<br/>bundle.py package --profile"]
    end

    subgraph USER["User Flow (Turnkey Deployment & Gaming)"]
        U1["Obtain Release Bundle .zip<br/>(e.g., q2e_bundle_gaming.zip)"] --> U2{"Deployment Method"}
        U2 -->|"Option A: One-Step USB Flashing"| U3["Run flash_bundle.py<br/>(Single USB-C Cable, JP1: 1-2)"]
        U3 --> U4["Step 1: esptool flashes ESP32<br/>Step 2: ESP32 streams FPGA bitstream to SOM Flash via JTAG<br/>Step 3: FPGA reloads from Flash"]
        U2 -->|"Option B: MicroSD Standalone"| U5["Copy bitstream to SD card<br/>/fpga/sram/<name>.fs"]
        U5 --> U6["Insert SD & Power On<br/>ESP32 auto-loads FPGA in ~5s"]
        U4 --> U7["Boot Apple //e via HDMI"]
        U6 --> U7
        U7 --> U8["Manage runtime via Web UI / REST API<br/>(Mount floppies/HD, switch profiles)"]
    end
```

### 2.1 Developer Flow (Engineering & Rapid Iteration)

The Developer Flow optimizes for rapid edit-compile-test cycles, zero wear on flash memory, and deep in-circuit visibility.

1. **Hardware Configuration**:
   - Board connected to development PC via USB-C (CH340C serial bridge).
   - Jumper **JP1** placed on pins **1-2** (connects ESP32 GPIOs 47/9/18/14 to FPGA JTAG via mux `U9`).
   - If using Gowin Logic Analyzer (GAO) or external Gowin download cable on header `J5`, set **JP1** to pins **2-3**.

2. **Cycle A: FPGA Gateware Development (Fast Volatile SRAM Load)**:
   - Make gateware changes in `Code/RTL/src/`.
   - Synthesize and run Place-and-Route:
     ```powershell
     powershell -File Code/RTL/tools/build.ps1 -Top q2e
     ```
     Produces `Code/RTL/impl/pnr/q2e.fs` (~577 KB binary bitstream).
   - Stream bitstream directly into FPGA SRAM over USB-C serial bridge in ~7 seconds:
     ```powershell
     python Tools/fpga_sram_load.py Code/RTL/impl/pnr/q2e.fs COM49 2000000
     ```
   - **Why this matters**:
     - No external JTAG dongle required.
     - Zero flash erase/write wear on the Tang Primer SOM SPI flash.
     - A cold power cycle safely returns the FPGA to its persistent baseline flash image.

3. **Cycle B: ESP32 Firmware Development**:
   - Make C/C++ firmware changes in `Code/Firmware/src/`.
   - Build and flash the ESP32 application directly via PlatformIO:
     ```powershell
     %USERPROFILE%\.platformio\penv\Scripts\pio.exe run -e esp32-s3-wroom-1-n16r8 -t upload --upload-port COM49
     ```
   - Monitor system logs, SPI link status, and dynamic ROM staging:
     ```powershell
     %USERPROFILE%\.platformio\penv\Scripts\pio.exe device monitor -p COM49 -b 115200
     ```

4. **Cycle C: Machine Profile Tuning & System Verification**:
   - Switch machine profile and apply hardware/firmware configuration:
     ```powershell
     python Tools/apply_profile.py --profile gaming
     ```
   - Run automated verification to validate that pins, partitions, ROM staging, and register maps conform to the Single Source of Truth:
     ```powershell
     python Tools/check_ssot.py
     python Tools/board_smoke.py COM49
     ```

5. **Cycle D: Packaging Release Bundles**:
   - When changes are validated, package the machine profile into a self-contained bundle for end users:
     ```powershell
     python Tools/bundle.py package --profile gaming
     ```
   - Generates `Release/Bundles/q2e_bundle_gaming.zip` containing `manifest.json`, `esp32_merged.bin`, and `fpga.fs`.

---

### 2.2 User Flow (Turnkey Deployment & Daily Operation)

The User Flow is designed for retrocomputing enthusiasts and gamers who want a seamless, appliance-like experience without installing EDA software, Gowin toolchains, or PlatformIO.

1. **Hardware Preparation**:
   - Ensure Tang Primer 20K SOM and W65C02 CPU are firmly seated.
   - Verify jumper **JP1** is set to pins **1-2** (factory default; ESP32 JTAG bridge enabled).
   - Format a MicroSD card as FAT32, copy desired disk images to `/Disks/` (e.g., `DOS33.woz`, `TotalReplay.hdv`), and insert it into the TF slot.
   - Connect HDMI to a 1080p/720p monitor and plug in a USB keyboard or Apple //e physical keyboard.

2. **Option A: One-Step Machine Profile Flashing via Single USB-C (`flash_bundle.py`)**:
   - Download the pre-packaged profile bundle (e.g., `Release/Bundles/q2e_bundle_gaming.zip` or `q2e_bundle_core.zip`).
   - Plug the board into the PC via a single USB-C cable.
   - Run the unified flasher:
     ```powershell
     python Tools/flash_bundle.py --bundle Release/Bundles/q2e_bundle_gaming.zip --port COM49
     ```
   - **How the one-step process works**:
     1. **Manifest Validation**: Inspects `manifest.json` inside the `.zip` and verifies CRC32 checksums for both `esp32_merged.bin` and `fpga.fs`.
     2. **Flashing Copper (ESP32-S3)**: Invokes `esptool` to write the complete firmware image (`bootloader.bin` @ `0x0`, `partitions.bin` @ `0x8000`, `firmware.bin` @ `0x10000`).
     3. **Bridge Communication**: Opens serial UART communication with the newly booted ESP32 firmware at 115200 baud and initiates the `FPGA_FLASH` protocol.
     4. **Streaming to Silicon**: Streams `fpga.fs` in binary blocks over serial UART into ESP32 PSRAM at high speed.
     5. **JTAG Programming**: The ESP32 drives its internal JTAG controller to erase, write, and verify the bitstream directly into the Tang Primer 20K SOM NOR flash (~16 seconds).
     6. **Reboot**: The ESP32 triggers `GW_RELOAD`, causing the FPGA to configure from flash immediately.
   - *(Optional)* To evaluate a profile temporarily without writing persistent SOM flash, pass `--sram`:
     ```powershell
     python Tools/flash_bundle.py --bundle Release/Bundles/q2e_bundle_core.zip --port COM49 --sram
     ```

3. **Option B: Standalone MicroSD Card Loading (PC-Free)**:
   - Place any GW2A-18 bitstream on the MicroSD card as `/fpga/sram/<name>.fs`.
   - Power on the board with JP1 on **1-2**.
   - During boot, Copper detects the file, loads it into FPGA SRAM over JTAG in ~5 seconds, and moves the file to `/fpga/sram/loaded/` to prevent unwanted re-loads on subsequent reboots.

4. **Runtime Control & Management**:
   - Once running, manage disks, display modes, volume, and machine configuration through the built-in Web UI or REST API over Wi-Fi (`http://192.168.4.1` in SoftAP mode) or WebSerial:
     - Mount floppy disk images (`.woz`, `.dsk`) to Slot 6 Drive 1/2.
     - Mount hard disk images (`.hdv`, `.2mg`) to Slot 7 Drive 1/2 (when profile enables Slot 7).
     - Switch profiles dynamically or perform soft/cold resets.

---

## 3. JP1 JTAG source selector

`JP1` (`JP_JTAG_SEL`, 1x3 2.54 mm header) drives the select pin of mux `U9`. Pin 1 is GND, pin 3 is
`+3V3_FPGA`, and pin 2 is `JTAG_SEL` (U9 pin 1, with `R25` 10 kΩ pull-up to `+3V3_FPGA`).

| Shunt | `JTAG_SEL` | U9 connects the FPGA JTAG lines to | Use |
| :---: | :---: | :--- | :--- |
| **1-2** (GND side) | 0 V | **B1 = ESP32** (GPIO 47/9/18/14) | ESP32 JTAG, OTA |
| **2-3** (3.3 V side) | 3.3 V | **B2 = J5 cable header** | Gowin cable on J5 |
| none | 3.3 V (via `R25`) | B2 = J5 cable header | Default |

> **Rev1 PCB silkscreen is WRONG.** The labels beside JP1 are swapped relative to the circuit:
>
> | Shunt | Rev1 silkscreen says | Circuit actually does |
> | :---: | :--- | :--- |
> | 1-2 (GND) | `JTAG` (Gowin cable) | **ESP32** |
> | 2-3 (3.3 V) | `ESP32` | **Gowin cable (J5)** |
>
> **Ignore the labels; go by the table above.** Find pad 1 by its square pad, or measure: pad 1
> reads 0 Ω to GND, pad 3 reads 3.3 V with the board on. Verified from the netlist (JP1.1 = GND,
> JP1.3 = `+3V3_FPGA`, U9 S low = B1 = ESP32) and the PCB text positions (`ESP32` at the pad 3/2
> end, `JTAG` at the pad 1 end). **All Rev1 boards keep this error** (the Rev1 PCB is not being
> changed); mark them by hand. The labels will be corrected in Rev2.

The unselected side is open (FET switch off), so the cable may stay plugged into J5 while the
ESP32 is selected. There is no firmware control of the selector on Rev1: GPIO 48 (`JTAG_BUF_EN`)
is not connected, and there is no software control.

---

## 4. Path A: Gowin USB cable on J5

### 3.1 Rules

- **Official Gowin USB download cable only.** It takes its I/O level from J5 pin 6 (`+3V3_FPGA`)
  and cannot back-power the board. Generic 3.3 V dongles (FT2232, CH347 and similar) drive fixed
  3.3 V or source power on pin 6, and back-power `+3V3_FPGA` through the `USBLC6` clamps when the
  board is off.
- The FPGA must be powered to be programmed. JTAG works whether or not the FPGA is configured.

### 3.2 Procedure

1. Board **off**. Set JP1 to **2-3** (or remove the shunt).
2. Power the board from USB-C (lab supply: 5 V).
3. Optional: hold **MENU** at power-up to keep the CPU in reset (the firmware only logs this today;
   the menu-hold path is not implemented yet).
4. Plug the Gowin cable into J5 (keyed box header, pin 1 = TCK).
5. Program (3.3), then unplug the cable.
6. Board off.

### 3.3 Gowin Programmer settings

- Scan the chain: it must find one `GW2A-18C` device. If it reports a different ID or none, go to
  [section 8](#8-troubleshooting).
- **SRAM test load:** Access Mode `SRAM Mode`, Operation `SRAM Program`, file `q2e.fs`. Lost on
  power-off or `RECONFIG_N`.
- **Permanent:** Access Mode `External Flash Mode`, Operation `exFlash Erase,Program thru
  GAO-Bridge` (as in Sipeed's Tang Primer 20K guide; check the operation names in your Programmer
  version). The FPGA reloads from flash on the next power-up or `RECONFIG_N`.
- Gowin EDA V1.9.12.04 is the project's tool version.
- Alternative (not yet tried on this board): openFPGALoader supports the Gowin cable as
  `-c gwu2x`, for example `openFPGALoader -c gwu2x q2e.fs` (SRAM) or `-f` (flash).

### 3.4 J5 pinout (2x5, 2.54 mm, shrouded)

| J5 pin | Net | Goes to | Protection |
| :---: | :--- | :--- | :--- |
| 1 | `JTAG_TCK_CAB` | U9 pin 3 (`1B2`) | `U10` ch. 1 (pins 1/6) |
| 2 | GND | | |
| 3 | `JTAG_TDI_CAB` | U9 pin 10 (`3B2`) | `U10` ch. 2 (pins 3/4) |
| 4 | NC | (NC on the Gowin cable) | |
| 5 | `JTAG_TDO_CAB` | U9 pin 13 (`4B2`) | `U8` ch. 1 (pins 1/6) |
| 6 | `+3V3_FPGA` | VCC reference for the cable | |
| 7 | `UART_TX_H` | `R77` 100 Ω to `FPGA_DBG_TX` (SO-DIMM 11, ball M11). **Not switched by U9** | `U16` ch. 1 |
| 8 | `UART_RX_H` | `R78` 100 Ω to `FPGA_DBG_RX` (SO-DIMM 1, ball T13). **Not switched by U9** | `U16` ch. 2 |
| 9 | `JTAG_TMS_CAB` | U9 pin 6 (`2B2`) | `U8` ch. 2 (pins 3/4) |
| 10 | GND | | |

Pins 7/8 carry the SOM debug UART straight to the FPGA (see [9](#9-known-gaps-and-doc-discrepancies)).
The gateware leaves pins 1/11 as inputs, so they are idle today.

---

## 5. Path B: cable on the SOM's own J1

The Tang Primer 20K module has its own JST SH 1.0 mm 8-pin `J1` (PRD 4.2.1). It goes **straight
to the FPGA balls, bypassing U9 and JP1**.

| SOM J1 pin | Signal | SO-DIMM / ball |
| :---: | :--- | :--- |
| 1 | +5 V (module input) — **do not feed from the cable** | |
| 2 | TMS | 143 / B8 |
| 3 | TDO | 147 / C6 |
| 4 | TCK | 149 / A7 |
| 5 | TDI | 153 / A6 |
| 6 | FPGA_RXO (debug UART RX) | 1 / T13 |
| 7 | FPGA_TXO (debug UART TX) | 11 / M11 |
| 8 | GND | |

- **JP1 must be on 2-3 or open** while J1 is used. With 1-2 the ESP32 is also on the JTAG lines
  and the two fight (the firmware IDCODE test drives TCK/TMS/TDI at every boot).
- With JP1 on 2-3, a cable on J5 is also connected to the same lines: use only one cable at a time.
- Connect the adapter's VREF to 3.3 V I/O, never to J1 pin 1.

---

## 6. Path C: ESP32 over JTAG (OTA)

### 5.1 What exists today

`Code/Firmware/src/fpga_jtag.c` bit-bangs JTAG at about 250 kHz (2 µs half-period). Every operation leaves
all four pins as plain inputs when it ends (safe in `FPGA_SAFE_MODE`).

- **IDCODE read** (`fpga_jtag_read_idcode()`): at every boot, after the FPGA_DONE wait. Section 5.3.
- **SRAM load from the SD card** (`fpga_jtag_load_sram_fs()`): at boot, after the SD mount,
  if `/fpga/sram/` holds a `.fs` file; on success the file moves to `/fpga/sram/loaded/`, so it
  loads once. Volatile (lost at power-off). Section 5.4. Bench-tested
  2026-10-30 (PRD 15.4): `som_test.fs` (4.6 Mbit) loads in about 5 s.
- **SRAM load from the PC over USB serial** (`fpga_serial.c`, `fpga_jtag_load_sram_bin()`): any
  time after boot, on request from `Tools/fpga_sram_load.py`. Section 5.5. Bench-tested
  2026-10-30: about 7 s.

- **SOM flash write from the PC over USB serial** (`fpga_jtag_write_flash_bin()`): `--flash` on
  the same tool. Section 5.6. Bench-tested 2026-10-31: about 16 s.

The SD-card flash install of PRD 4.2.5 (one-shot `/fpga/*.fs` from the card) is **not implemented yet**;
the flash writer above is the part it would call. Gowin flash programming from the
ESP32 is an open item (PRD 17 O5, PRD 16 risk "ESP32 as FPGA programmer").

### 5.2 ESP32 pins

| Signal | GPIO | Module pin (`U6`) | U9 pin (`B1`) | Direction (ESP side) |
| :--- | :---: | :---: | :---: | :--- |
| `ESP_TCK` | 47 | 24 | 2 | out |
| `ESP_TMS` | 9 | 17 | 5 | out |
| `ESP_TDI` | 18 | 11 | 11 | out |
| `ESP_TDO` | 14 | 22 | 14 | in (internal pull-up on during the read) |
| `FPGA_DONE` | 40 | 33 | – | in (SO-DIMM 136) |
| `FPGA_RECONFIG_N` | 41 | 34 | – | open-drain (SO-DIMM 96); not pulsed in safe mode |

### 5.3 Reading the boot log (115200 baud, `pio device monitor`)

```
fpga_jtag: U9 probe: TMS=1 TDI=1 (1 = connected through U9)
q2e: JTAG IDCODE 0x0000081B: GW2A-18 found
```

Before driving, the firmware sets TMS/TDI as inputs with ~45 kΩ pull-downs. `R19`/`R23` (10 kΩ,
FPGA side) win only if U9 connects the ESP32 through to the FPGA side.

| Probe | IDCODE | Meaning |
| :--- | :--- | :--- |
| TMS=1 TDI=1 | `0x0000081B` | All good |
| TMS=0 TDI=0 | `0xFFFFFFFF` | U9 not connecting the ESP32: JP1 on 2-3/open, U9 missing/unpowered (`+3V3_FPGA` off: SOM not seated or not powered) |
| TMS=1 TDI=1 | `0xFFFFFFFF` | Path in is fine, TDO not coming back: SOM TDO (147), U9 pin 12/14, FPGA unpowered core, a cable on SOM J1 holding lines |
| TMS=1 TDI=1 | `0x00000000` | TDO stuck low: short on `JTAG_TDO`/`ESP_TDO`, or something else driving it |
| one of TMS/TDI = 0 | anything | That line is open or shorted (TMS: R20/R19, U9 7/5; TDI: R21/R23, U9 9/11) |
| TMS=1 TDI=1 | other value | Signal integrity or bit shift: bad TCK (R24, U9 4/2), wrong TAP walk; compare with the bit pattern of `0x081B` shifted by 1 |

Note: U9 is a FET switch powered at 3.3 V, so a high passes through it at only ~2.4 V; the
firmware's TDO pull-up restores the level. A scope on the FPGA side of U9 will show highs near
2.4 V driven by the ESP32 — that is normal.

### 5.4 SRAM load from the SD card

Loads a bitstream into the FPGA SRAM without a cable. Use it to test a design. The SOM flash is
not touched, so a power cycle without the file brings back the flash image.

1. Build the bitstream: `powershell -File Code/RTL/tools/build.ps1 -Top q2e` gives
   `Code/RTL/impl/pnr/q2e.fs` (any Gowin `.fs` for the GW2A-18 works, no conversion).
2. Copy it to the SD card as **`/fpga/sram/<name>.fs`**. If several are there, the first one the
   directory listing returns is used, so keep one. Not in `/fpga` itself: a `.fs` there is the
   PRD 4.2.5 **flash** install (not implemented yet).
3. `JP1` on **1-2**, SOM seated, no cable on SOM `J1`. Card in, power on (or reset the ESP32).
4. The ESP32 reads the IDCODE, mounts the card, packs the file into PSRAM, then loads it into
   SRAM (data clocked with direct GPIO register writes; `FAST_NOPS` in `fpga_jtag.c` sets the TCK
   half period, raise it if a load shows `CRC_ERR=1`). The log:
   ```
   fpga_jtag: load: 4617424 bits, checksum 0xBAF0, status before 0x00006020
   fpga_jtag: load: written in 2381 ms, status 0x00006020 (DONE_FINAL=1 CRC_ERR=0)
   q2e: JTAG SRAM load OK, FPGA_DONE=1
   q2e: moved /sdcard/fpga/sram/som_test.fs to /sdcard/fpga/sram/loaded/som_test.fs (copy it back to load it again)
   ```
5. After a good load the file is **moved to `/fpga/sram/loaded/`** (an older copy of the same name
   there is replaced), so the next boot does not load it again and the flash image comes back at
   the next power cycle. To load it again, move it back to `/fpga/sram/`. A failed load leaves the
   file in place, so it is retried at the next boot.

The load runs only after a good IDCODE. The sequence is the
Gowin one used by openFPGALoader (`src/gowin.cpp`): `CONFIG_ENABLE` (wait for edit mode),
`ERASE_SRAM` (wait for the erase flag), `XFER_DONE`, `CONFIG_DISABLE`; then `CONFIG_ENABLE`,
`INIT_ADDR`, `XFER_WRITE`, the bits in file order, the header `CheckSum` (`0x0A` ... `0x08`),
`CONFIG_DISABLE`. Every load and flash write first checks that the bitstream carries the GW2A-18
IDCODE after its sync word (`A5 C3 06 00 00 00 00 00 08 1B`) and refuses anything else before the
FPGA is touched. If the status shows `CRC_ERR` (a failed flash boot, below), openFPGALoader's
undocumented `gw2a_force_state` sequence runs before the erase. A failed SRAM load is retried
once. All JTAG calls share one mutex, so the self-test ID read waits for a load in progress.
Each instruction is followed by 6 TCK clocks in Run-Test/Idle; without them the
FPGA ignores the commands (status unchanged, old image keeps running).

**Status register** (instruction `0x41`, bits used here):

| Bit | Name | In the log |
| :---: | :--- | :--- |
| 0 | CRC error | must be 0 after the write |
| 5 | Memory erase done | set after `ERASE_SRAM` |
| 7 | Edit mode | set between `CONFIG_ENABLE` and `CONFIG_DISABLE` |
| 10 | Non-JTAG configuration active | 1 while the FPGA keeps retrying a failed flash boot |
| 13 | DONE_FINAL | 0 after the erase, 1 after a good load |

| Seen | Meaning |
| :--- | :--- |
| Status the same before and after the erase, old design still running | Commands not executed: Idle clocks missing or the TAP walk is wrong (firmware) |
| `timeout waiting for edit mode` / `erase` | FPGA not accepting config commands: check `+3V3_FPGA`, a cable on SOM J1, or a bitstream with JTAG as GPIO (7.3) |
| `CRC_ERR set (failed flash boot): forcing the GW2A out of it` | The flash image fails its CRC (status `0x2421`/`0x4421`), so the FPGA keeps retrying it: blank HDMI, LEDs on their pull-ups, flash JEDEC `FF FF FF`. The force sequence clears it (status `0x4000`); rewrite the flash (5.6) to fix the cause |
| `DONE_FINAL=0` or `CRC_ERR=1` after the write | Bad or truncated file, wrong device, or bit errors on TDI/TCK (scope U9 pins 4/9) |
| `load OK` but the design does not change | Check that the right file was loaded (log line 1) and that it is not the same design as in flash |

### 5.5 SRAM load from the PC over USB serial

Same SRAM load as 5.4, but the bitstream comes from the PC through the ESP32's USB-C console port
(CH340C), so no SD card or JTAG cable is needed.

1. `JP1` on **1-2**, SOM seated, board on, USB-C to the PC. Close `pio device monitor` (it holds the port).
2. Wait for the ESP32 to finish booting (log line `fpga_serial: listening for FPGA_SRAM`).
3. Run:
   ```
   python Tools/fpga_sram_load.py Code/RTL/impl/pnr/q2e.fs COM49
   ```
   The script packs the `.fs` into binary (577 KB for the GW2A-18) and sends it at 2 Mbaud with a
   CRC32. The ESP32 holds it in PSRAM, checks the CRC, then loads it over JTAG. Opening the port does
   not reset the ESP32 (DTR/RTS are held off before the port opens). Any later connection that
   asserts RTS does, and the FPGA goes back to its flash image: see the note in section 1.1.
   ```
   FPGA_SRAM READY
   sent 577178 bytes in 3.8 s at 2000000 baud
   fpga_jtag: load: 4617424 bits, checksum 0xBAF0, status before 0x00006020
   fpga_jtag: load: written in 2381 ms, status 0x00006020 (DONE_FINAL=1 CRC_ERR=0)
   FPGA_SRAM OK
   total 6.4 s
   ```
   An optional third argument sets the transfer baud (default 2000000; try 921600 if transfers fail).

Protocol (in `Code/Firmware/src/fpga_serial.c`): the PC sends `FPGA_SRAM <bytes> <crc32> <checksum> <baud>`
at 115200; the ESP32 answers `FPGA_SRAM READY`, both switch to `<baud>` for the data and back to
115200, then the ESP32 answers `FPGA_SRAM OK` or `FPGA_SRAM FAIL <reason>`.

| Reply | Meaning |
| :--- | :--- |
| no reply (timeout) | Port wrong or busy, or the ESP32 still booting (the SD load and Wi-Fi run first) |
| `FAIL no IDCODE` | JTAG path not reaching the FPGA: `JP1` on 2-3, SOM not seated (5.3) |
| `... is for GW5A-25, not the Rev1 GW2A-18` | The script refuses a `.fs` whose `//Device:` header is not GW2A-18 |
| `FAIL transfer` | Bytes lost or corrupted at the high baud: the script retries twice, then pass `921600` |
| `FAIL not a GW2A-18 bitstream` | No sync word or a different IDCODE in the data: nothing was erased or written |
| `FAIL JTAG` | Same as a failed SD load: see the `fpga_jtag: load:` lines and 5.4 |

A `.fs` waiting in `/fpga/sram/` on the SD card is loaded at the next boot (5.4) and replaces the
design you loaded over serial.

### 5.6 SOM flash write from the PC over USB serial (persistent)

Same tool and protocol as 5.5 with `--flash` (command `FPGA_FLASH`). The bitstream survives power-off.

```
python Tools/fpga_sram_load.py Code/RTL/impl/pnr/q2e.fs COM49 --flash
```

The ESP32 erases the FPGA SRAM (so the FPGA lets go of its flash), then uses the GW2A JTAG-to-SPI
instruction `0x16` (as openFPGALoader) to talk to the SOM flash: JEDEC ID, clear block protection if
set, 64 KB block erase from address 0, 256-byte page program, read back and compare, then `RELOAD`
(`0x3C`) so the FPGA boots from the new image. Good run (2026-10-31, `som_test`, 577,178 bytes):

```
fpga_jtag: flash: JEDEC ID 0B 40 17, SR 0x00, 577178 bytes to write     <- XTX XT25F64 (64 Mbit)
fpga_jtag: flash: erased 576 KB in 920 ms
fpga_jtag: flash: written in 5716 ms
fpga_jtag: flash: verified in 9940 ms
fpga_jtag: flash: after reload status 0x00006020 (DONE_FINAL=1 CRC_ERR=0)
FPGA_FLASH OK
```

A failure at any step still sends `RELOAD`. If the flash is left half-written the FPGA won't boot
(red 4 Hz status); it is recovered by running the command again, or with an SRAM load (5.5).
A failed `verify` names the first wrong address; raise `FAST_NOPS` in `fpga_jtag.c` if reads look
shifted or noisy.

---

## 7. ESP32 firmware flashing

Independent of JTAG and JP1.

- USB-C `J_USBC1` carries the CH340C USB-UART (`U2`, hand-fitted). DTR/RTS auto-reset puts the
  ESP32 into the bootloader.
- From `Code/Firmware/`: `pio run -t upload`, then `pio device monitor` (115200). Env
  `esp32-s3-wroom-1-n16r8` (release) or `esp32-s3-wroom-1-n16r8-developer`.
- If auto-reset fails: hold **BOOT**, tap **EN**, release BOOT, then upload.
- The ESP32's own USB-Serial-JTAG (GPIO 19/20) is used for USB host port 2, so Rev1 has **no ESP32
  hardware debugger**; debugging is by UART log only.
- Strapping pins (PRD 13): GPIO 0/46 (boot mode), 45 (flash voltage), 3 (JTAG source, held high by
  the SD CMD 10 kΩ pull-up). Nothing on the board may fight their reset levels.
- After a `Web/` change: `npm run export` in `Web/`, then rebuild and flash the MCU.

---

## 8. Circuit reference

From the Rev1 netlist (`Hardware/mainboard/kicad/jtag.kicad_sch`, sheet "3 JTAG").

### 7.1 U9 (`74CBTLV3257PW`, TSSOP-16, LCSC C546455, hand-fitted)

S low: A ↔ B1 (ESP32); S high: A ↔ B2 (cable). `~OE` (pin 15) tied to GND, so a channel is always
on. VCC pin 16 = `+3V3_FPGA`, GND pin 8. With `+3V3_FPGA` off, every switch is open.

| Channel | A (FPGA side) net, pin | Series R → SO-DIMM | B1 (ESP32) | B2 (cable) |
| :--- | :--- | :--- | :--- | :--- |
| TCK | `JTAG_TCK_B`, pin 4 | `R24` 33 Ω → `JTAG_TCK`, 149 (A7) | pin 2 `ESP_TCK` (GPIO 47) | pin 3 `JTAG_TCK_CAB` (J5.1) |
| TMS | `JTAG_TMS_B`, pin 7 | `R20` 33 Ω → `JTAG_TMS`, 143 (B8) | pin 5 `ESP_TMS` (GPIO 9) | pin 6 `JTAG_TMS_CAB` (J5.9) |
| TDI | `JTAG_TDI_B`, pin 9 | `R21` 33 Ω → `JTAG_TDI`, 153 (A6) | pin 11 `ESP_TDI` (GPIO 18) | pin 10 `JTAG_TDI_CAB` (J5.3) |
| TDO | `JTAG_TDO`, pin 12 | direct → 147 (C6) | pin 14 `ESP_TDO` (GPIO 14) | pin 13 `JTAG_TDO_CAB` (J5.5) |
| S | `JTAG_SEL`, pin 1 | – | JP1 1-2 | JP1 2-3 / `R25` |

### 7.2 Passives and protection

| Ref | Value | Where | Purpose |
| :--- | :--- | :--- | :--- |
| `R19` | 10 kΩ | `JTAG_TMS` (SO-DIMM 143) to `+3V3_FPGA` | TMS idle high: TAP stays in reset when undriven |
| `R23` | 10 kΩ | `JTAG_TDI` (SO-DIMM 153) to `+3V3_FPGA` | TDI idle high |
| `R25` | 10 kΩ | `JTAG_SEL` to `+3V3_FPGA` | Default = cable |
| `R20`, `R21`, `R24` | 33 Ω | TMS, TDI, TCK between U9 and the SO-DIMM | Damping |
| `R77`, `R78` | 100 Ω | J5.7/8 to SO-DIMM 11/1 | Debug UART series |
| `U8` | USBLC6-2SC6 | TDO (1/6), TMS (3/4) at J5 | ESD; pin 5 = `+3V3_FPGA`, pin 2 = GND |
| `U10` | USBLC6-2SC6 | TCK (1/6), TDI (3/4) at J5 | ESD |
| `U16` | USBLC6-2SC6 | UART TX (1/6), RX (3/4) at J5 | ESD |

There is **no TCK pull-down on the mainboard**; TCK is undefined when no source drives it. Gowin UG290 (Table 5-3, note 2) asks for a 4.7 kΩ TCK pull-down on the PCB. For a bench test, a 4.7 kΩ resistor from the SO-DIMM side of `R24` to GND adds it (errata B3).

### 7.3 Bitstream settings that affect JTAG

The Gowin dual-purpose option "Use JTAG as regular IO" must stay **off** (default; the build TCLs
in `Code/RTL/tools/` do not set it). A bitstream with it on, written to flash, turns the JTAG pins into
user I/O after every boot and locks the cable and the ESP32 out. See UG290
(`Documents/Datasheets/UG290-2.3E_Gowin FPGA Products Programming and Configuration Guide.pdf`) for recovery.
The same applies to the SSPI/MSPI/READY/DONE dual-purpose options: change them only on purpose.

---

## 9. Troubleshooting

Work top to bottom; each step assumes the ones before pass. Measure with the board **powered**
unless stated (U9 is open when unpowered, so resistance checks through it are meaningless).

### 8.1 Power and basics

| Check | Where | Expected |
| :--- | :--- | :--- |
| `+3V3_FPGA` | J5 pin 6, U9 pin 16, JP1 pin 3 | 3.3 V ±3 % (made by the SOM; 0 V means SOM not seated / not powered) |
| U9 ground and enable | U9 pins 8 and 15 | 0 V |
| `JTAG_SEL` | JP1 pin 2 / U9 pin 1 | 0 V with 1-2, 3.3 V with 2-3 or open |
| U9 fitted | visual | U9 is **hand-fitted** (not placed by JLC); check orientation (pin 1) and solder on all 16 pins |
| FPGA_DONE | ESP GPIO 40, `LED_DONE` (`LED1`) | high/lit when a bitstream loaded; JTAG works even if low |

### 8.2 Gowin Programmer finds no device / wrong ID (cable on J5)

**Rev1 status: kept in view.** The mainboard side checks out (PRD 15.4) but the cable finds no
device; use the ESP32 path (5.5, 5.6).

1. JP1 really on 2-3 or open (**not** the end labelled `JTAG` — that is 1-2, see 2).
2. J5 pin 6 at 3.3 V: the cable needs it as its reference; without it the cable reads nothing.
3. Cable seated the right way round (keyed shroud; pin 1 = TCK). Cable driver installed, cable
   shows up in Programmer's cable settings. Try a lower cable frequency (e.g. 2.5 MHz or less).
   **Which downloader?** J5 is the official Gowin cable pinout (UG112: 1 TCK, 3 TDI, 5 TDO,
   6 VCC, 9 TMS). The **XiaoMeige (小梅哥) Gowin downloader** has a different native pinout
   (= its own boards, e.g. the ACG525 eval board P5: 1 TCK, 3 TDO, 4 VCC, 5 TMS, 9 TDI); for
   Gowin-pinout boards like J5 it needs **its black adapter board**. With the plain ribbon on J5,
   TDI/TDO/TMS and VCC land on the wrong pins and Programmer reports "Gowin Device not found".
   Use the Gowin driver (`Programmer\driver\GowinUSBCableDriverV4`), not LibUSB; keep the
   cable under 20 cm.
3a. **U9 fitted the right way round** (hand-fitted part). Marking `CL257`; pin 1 is at the
   moulded dimple and must sit on the footprint's pin 1 (`JTAG_SEL`, next to `R25`). Check with
   the board off: U9 pin 8 and pin 15 beep to GND; U9 pin 16 to the +3.3 V side of `C14`. If
   pin 8 is the one on +3.3 V, the chip is rotated 180° and both JTAG paths fail.
4. Nothing else on the chain: no cable on SOM J1, ESP32 not selected.
5. Idle levels on the FPGA side, cable plugged in, not scanning:
   TMS (SO-DIMM 143 side of `R20`) ≈ 3.3 V, TDI (153 side of `R21`) ≈ 3.3 V.
6. Scope while scanning: TCK at the SO-DIMM side of `R24` toggles; TMS/TDI follow; TDO at J5
   pin 5 toggles. A high on the FPGA side of U9 is ~2.4 V (FET switch), normal.
   - TCK missing on the FPGA side but present at J5.1: U9 pin 3 → 4, `R24`.
   - All in, no TDO: SOM (TDO = 147/C6), U9 pins 12 → 13, `U8` pins 1/6 not shorted to GND.
7. ESD parts: a damaged `USBLC6` can clamp a line. With the board **off**, each JTAG line at J5
   to GND should look like a diode (not near 0 Ω).
8. Try SOM J1 with the same cable (section 4). If J1 works and J5 does not, the fault is in U9,
   the resistors, the ESD arrays or J5; if neither works, suspect the SOM, its power, or a
   bitstream that disabled JTAG (7.3).

### 8.3 Programs, but the design does not start

- SRAM mode loads are lost on power-off and on `RECONFIG_N`; write to flash for a permanent load.
- After a flash write, power-cycle (or pulse `RECONFIG_N`) and check `FPGA_DONE`/`LED_DONE`.
- `FPGA_SAFE_MODE 1` in `Code/Firmware/src/main.c` means the ESP32 never pulses `RECONFIG_N`; that is
  intentional during bring-up.
- `MCU` log: `FPGA_DONE low after 500 ms` then `recovery mode (red 4 Hz)` = flash empty or bad
  bitstream. Re-flash with the cable.
- Wrong pin constraints: rebuild after `python Code/RTL/tools/gen_cst.py`; `python Tools/check_ssot.py`
  confirms `pins.csv` matches the PRD.

### 8.4 ESP32 IDCODE test fails

Use the table in 5.3, then:

1. JP1 really on **1-2** (pad 1 = GND; ignore the silkscreen).
1a. SOM pressed into both socket latches. A loose SOM floats TDO: IDCODE `0xFFFFFFFF` with
   `U9 probe: TMS=1 TDI=1`.
2. U9 pin 1 at 0 V. If it reads ~3.3 V with the shunt on, the shunt is on the wrong pair or JP1
   pad 2 is not soldered.
3. ESP side highs at U9 pins 2/5/11 during the read (it is short: trigger the scope on TCK, or
   loop the read in a test build).
4. No cable on SOM J1.
5. Module pins: U6 pin 24 (GPIO 47), 17 (GPIO 9), 11 (GPIO 18), 22 (GPIO 14) soldered (the ESP32
   module is hand-fitted; its ground pad needs hot air or a hot plate).

### 8.7 Board back-powered / FPGA warm with the board off

A generic JTAG dongle is feeding `+3V3_FPGA` through the `USBLC6` VBUS pins. Unplug it, use the
Gowin cable only, and always power the board before plugging in a cable.

For Rev 1 hardware notes and troubleshooting (such as the swapped JP1 silkscreen), see [TROUBLESHOOTING.md](TROUBLESHOOTING.md).
