# Project Quercetin //e 20K (Q2e): Product Requirements Document

**Status:** Rev 1 Release (2026-11-24) — board, RTL, firmware, and Web UI are the SSOT
**Date:** November 2026
**Author:** Terence Ang ([www.terenceang.com](https://www.terenceang.com))
**Company:** motionfxdesign
**Target hardware:** Sipeed Tang Primer 20K core module (Gowin GW2A-LV18PG256C8/I7) + custom 3.3 V-logic mainboard (5 V input) + physical WDC W65C02S CPU + ESP32-S3-WROOM-1-N16R8

**Names:** the FPGA is Silicon, the ESP32 is Copper, and the optional add-on boards (Wings) are named after elements: Iron Wing (disk and SmartPort), Gold Wing (expansion slots), Carbon Wing (keyboard and paddles), plus the future Neon Wing (sound) and Argon Wing (analog video). The main PCB is the mainboard.

This folder is the PRD. Each chapter is one file; chapter number = file number. Section numbers inside a chapter are `chapter.section.sub` (for example 12.2 is section 2 of chapter 12). Requirement labels (FR1.1, NFR and so on) are used across chapters; the table at the end shows where each is defined.

## Chapters

| Ch | File | Topic |
|---|---|---|
| 1 | [01-system-overview](01-system-overview.md) | Vision, objectives, block diagram |
| 2 | [02-hw-mainboard-core](02-hw-mainboard-core.md) | Hardware goals, 65C02, SRAM, power, clocks, passives |
| 3 | [03-hw-mainboard-io](03-hw-mainboard-io.md) | HDMI, microSD, RTC, buttons/LEDs/mechanical, BOM |
| 4 | [04-hw-fpga-som](04-hw-fpga-som.md) | Tang module pinout, JTAG/OTA link, flash programming |
| 5 | [05-hw-wings](05-hw-wings.md) | Optional Wings: Iron (disk and SmartPort), Gold (slots), Carbon (keyboard and paddles) |
| 6 | [06-fpga-core-video](06-fpga-core-video.md) | LUT/BRAM budget, DDR3, Apple //e core (FR1), video (FR2.1-2.3) |
| 7 | [07-fpga-audio](07-fpga-audio.md) | Speaker, Soft Mockingboard, mixer, HDMI audio |
| 8 | [08-fpga-rtc](08-fpga-rtc.md) | Dallas No-Slot Clock |
| 9 | [09-fpga-z80-softcard](09-fpga-z80-softcard.md) | Z-80 CP/M SoftCard |
| 10 | [10-fpga-disk](10-fpga-disk.md) | Disk II, ProDOS/SmartPort, FPGA SD HD (FR3) |
| 11 | [11-fpga-mouse-card](11-fpga-mouse-card.md) | Apple II Mouse Interface Card (670-0030) |
| 12 | [12-spi-link](12-spi-link.md) | SPI pins, protocol, opcodes, configuration opcodes |
| 13 | [13-mcu-firmware](13-mcu-firmware.md) | ESP32 pin map, flash plan |
| 14 | [14-services](14-services.md) | Mounts, serial/modem (FR4), web and REST API (FR5), status/buttons (FR6), capture (FR7), updates/security |
| 15 | [15-nfr-verification](15-nfr-verification.md) | NFRs, acceptance tests |
| 16 | [16-roadmap-risks](16-roadmap-risks.md) | Milestones 1-13, risks |
| 17 | [17-decisions](17-decisions.md) | Open items, design decisions, open questions |
| 18 | [18-legal-nongoals](18-legal-nongoals.md) | Licensing, non-goals |

## Where the functional requirements are defined
| FR | Where |
|---|---|
| FR1.1-1.5 CPU, memory, slots, input, compatibility | 6.3 |
| FR2.1-2.3 video, output, audio | 6.4 |
| FR3.1-3.4 floppy, hard disk, physical Disk II, SD HD | 10.1-10.4 |
| FR3.5 mount persistence | 14.1 |
| FR3.6 SoftCard | 9 |
| FR4.1-4.3 serial, modem, clock | 14.2 |
| FR5.1-5.8 web | 14.3 |
| FR6.1-6.5 status, LEDs, buttons | 14.4 |
| FR7.1-7.5 capture, cheats | 14.5 |
