# 1. System Overview

> Part of the Q2e PRD, see [index](00-index.md).


## 1.1 Executive Summary & Core Objectives

### 1.1.1 Project Vision
The **Project Quercetin //e 20K** (**Q2e**) project creates a faithful, cycle-accurate, and expanded reproduction of the **Apple //e** computer utilizing modern, low-cost FPGA and microcontroller hardware:
- **FPGA (Silicon)**: Sipeed Tang Primer 20K SO-DIMM core module (Gowin GW2A-LV18PG256C8/I7).
- **MCU (Copper)**: Espressif ESP32-S3-WROOM-1-N16R8 module (16 MB quad flash, **8 MB octal PSRAM**; decided), soldered on the Apple //e clone board with its own support circuit (§2.2.5). It reaches the FPGA only through the SPI link (a PMOD-style connector or board traces), a few sideband lines (interrupt, done) and the JTAG programming link (4.2); every other ESP32 pin is isolated from the FPGA. The microSD card, USB, Bluetooth and Wi-Fi are reachable only by the ESP32-S3.
- **Web Interface**: React 19 + TypeScript single-page application served directly by the MCU over Wi-Fi.

### 1.1.2 Core Objectives
1. **Cycle-Accurate Apple //e Core**: Real WDC 65C02 CPU on its own bus, 128 KB SRAM (64 KB main + 64 KB auxiliary 80-column / double-res), motherboard invariants (**RamWorks III 16MB** in DDR3 via `$C073`, runtime selectable 64 KB–16 MB, and configurable RTC architecture: **Dallas DS1216 NSC** default, **ProDOS Clock Patch**, **ThunderClock**, or **None**), and authentic MMU/IOU bank-switching.
2. **High-Definition Video & Audio Output**: HDMI output at 720×480p with accurate NTSC artifact color decoding, monochrome phosphor modes (Green, Amber, B&W), scanlines, 720x480 boot splash framebuffer, 48 kHz stereo audio over HDMI **and** a simultaneously active twin 2-pin SH1.0 speaker line-out driven by an on-board PCM5102A I²S DAC.
3. **Modular Expansion Slot Backplane**: Configurable expansion slot architecture (`a2_slots.v`) supporting 5 machine profiles (`core`, `cpm`, `diagnostic`, `gaming`, `gui`), including the Apple II Mouse Interface Card (670-0030) with 342-0270-C ROM, Super Serial Card (6551 ACIA), Mockingboard C (dual AY-3-8910 + dual SSI263 speech), Z-80 SoftCard (T80 core), Disk II Controller, ProDOS Hard Disk, and 1983 Diagnostic Card.
4. **Dynamic ROM Staging**: The FPGA images and bundles carry no ROMs. The user keeps the common ROM dumps beside the bundle; `Tools/flash_bundle.py` picks the ones the profile needs, checks each CRC against `roms.csv`, converts them and uploads them to SPIFFS (`/spiffs/roms/*.rom`). At every boot Copper stages those into the FPGA over SPI (`cmd 0x47`) before releasing the CPU (decision 58).
5. **Dual-Tier Disk Subsystem**:
   - High-fidelity **Disk II Floppy Emulation** (bitstream held in DDR3 Region 1 and played a word at a time; GCR handled by Copper).
   - High-throughput **ProDOS Hard Disk Emulation** (two volumes in slot 7 through block and SmartPort entries, served from DDR3 Region 4 and filled from SD card over SPI in <0.6 ms).
6. **Wireless Management & Telemetry**: Embedded Wi-Fi web interface to mount/eject disks, manage an SD card library, stream mouse/keyboard/paddle input, configure hardware options, monitor machine profiles and staged ROM status (`GET /api/profile`), and monitor machine performance (the same settings are available over the serial console; there is no on-screen menu, the OSD is a non-goal, 19.2 item 10).
7. **Modern Communications**: Virtual Super Serial Card (SSC) in **slot 1 or 2** (slot 2 in the `gui`, `cpm` and `diagnostic` profiles) — a 6551 ACIA at +$8 of the slot's I/O with 341-0065 ROM (slot page and `$C800-$CFFF`) — bridged to a Hayes AT + telnet modem on the ESP32 (Telnet/BBS). A virtual Uthernet II Ethernet card is a non-goal for rev1 (19.2).

---

## 1.2 System Concept & Architecture Block Diagram

```
                    ┌─────────────────────────────────────────────────────┐
                    │                      USER                           │
                    └───────────┬─────────────────────────────┬───────────┘
                                │ HDMI                        │ USB/BLE input, Wi-Fi browser
                                ▼                             ▼
┌──────────────────────────────────────────────────┐   ┌──────────────────────────────────────────────────┐
│              SILICON (FPGA Domain)               │   │               COPPER (MCU Domain)                │
│              Gowin Tang Primer 20K               │   │              ESP32-S3-WROOM-1 N16R8              │
├──────────────────────────────────────────────────┤   ├──────────────────────────────────────────────────┤
│ • Clocks for external WDC 65C02 (1.023 MHz+)     │   │ • FreeRTOS dual-core engine                      │
│ • 128 KB ext. SRAM (main+aux), ROM in BRAM       │   │ • 1-bit SDMMC host (microSD)                     │
│ • RamWorks III 16MB & Configurable RTC (NSC)     │   │ • Dynamic ROM Staging Engine (SPI cmd 0x47)      │
│ • Modular Slot Interconnect (a2_slots.v)         │   │ • Disk II track loader & GCR processor           │
│ • Apple Mouse (670-0030) & 1983 Diagnostic Card  │   │ • ProDOS block request handler                   │
│ • Video generator (Text 40/80, GR, HGR, DHGR)    │   │ • SSC bridge / Telnet modem client               │
│ • 720x480 Boot Splash Framebuffer (Region 3)     │   │ • SPI slave interface (DMA-backed, 1 CS)         │
│ • HDMI serializer & audio mixer ($C030 toggle)   │   │ • Gzip React 19 HTTP server & REST API           │
│ • SPI master (single CS, telemetry frame)        │   │ • Real-time Mouse / Input Streamer (0xFF 0x05)   │
│ • 128 MB DDR3: aux RAM, disk caches, ProDOS HD   │   │ • Power sequencing, FPGA JTAG & Profile State    │
└─────────────────────────┬────────────────────────┘   └────────────────────────┬─────────────────────────┘
                          │                                                     │
                          └───────────── SPI link (single CS) ───────────────────┘
                                        • channel ID in the packet header
                                          (Disk, Serial / SSC, Network, Input & Control)
                                        • plus JTAG programming link and sideband lines (4.2)

 Mainboard (2.2.3, 2.2.4, 2.2.3.5):
   USB-C (5 V, fixed 5.1k Rd on CC, no CC controller or PD chip in rev1) -> +5V_MAIN
   +5V_MAIN feeds the Tang module, HDMI and the expansion bus; the CPU and SRAM run at 3.3 V from the module
   14.318 MHz oscillator -> FPGA; the 27 MHz HDMI clock comes from the Tang module's own oscillator
   External: WDC 65C02 and 128K x 8 SRAM on the CPU bus, microSD on the ESP32, USB-C host power (no HID stack in Rev 1)
```

