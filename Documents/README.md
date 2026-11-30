# Quercetin //e 20K Documentation

All project documentation lives under `Documents/`, organized into five folders.

## Recommended Reading Sequence

### End Users & Board Builders
1. [README.md](../README.md) — Overview, **Building the Project** (full/partial PCBA, `ibom.html`, install `U12` CPU last), and hardware warnings.
2. [Guides/TROUBLESHOOTING.md](Guides/TROUBLESHOOTING.md) — Critical safety rules (`JP1 1–2`, pre-solder `U12` sig-gen check, SRAM-only interlocks) and symptom-by-symptom fixes.
3. [Guides/SELFTEST.md](Guides/SELFTEST.md) — Running `Release\Q2e-Flasher.bat`, interpreting all self-test rows (including `SOM Flash ID` & `ESP32 Chip ID`), and scoping the 32 `U12` CPU pads before soldering the 65C02.
4. [Machine/ROMs/README.md](../Machine/ROMs/README.md) & [Release/README.md](../Release/README.md) — Supplying Apple //e ROM dumps, factory profile bundles, and flashing via WebFlasher / Web UI.

### Developers & Contributors
5. [Guides/BUILDING.md](Guides/BUILDING.md) — Toolchain setup (Gowin EDA, PlatformIO, Node/Vite) and building Silicon, Copper, and Web UI from source.
6. [Guides/PROGRAMMING.md](Guides/PROGRAMMING.md) — Image/firmware pairing rules (§1.1), JTAG/serial loader protocol, and `JP1` details.
7. [Guides/SLOT_ARCHITECTURE.md](Guides/SLOT_ARCHITECTURE.md) & [Guides/BOOT_SEQUENCE.md](Guides/BOOT_SEQUENCE.md) — Backplane slots, profile schema, cold/warm reset contract, and boot scan order.
8. [PRD/00-index.md](PRD/00-index.md) — Full formal hardware, RTL, firmware, and protocol specifications (chapters `00`–`18`).

---

## 1. [PRD/](PRD/00-index.md) — Product Requirements Document
Formal hardware, gateware, firmware, protocol, verification, and decision chapters (`00`–`18`). Start at [PRD/00-index.md](PRD/00-index.md).

## 2. Guides (`Guides/`)
Operational and architectural guides for building, flashing, and debugging the Rev 1 board:

| Guide | Purpose |
| :--- | :--- |
| [TROUBLESHOOTING.md](Guides/TROUBLESHOOTING.md) | Hardware safety warnings, pre-solder CPU sig-gen rule, and end-user symptom troubleshooting |
| [SELFTEST.md](Guides/SELFTEST.md) | Rev 1 unattended boot self-test bitstream, `Q2e-Flasher.bat`, and 5-mode CPU-socket signal generator |
| [BUILDING.md](Guides/BUILDING.md) | Fresh-clone setup: supplying ROM dumps, building Silicon & Copper, flashing, and first boot |
| [PROGRAMMING.md](Guides/PROGRAMMING.md) | Flashing workflows, JP1 JTAG selector, ESP32 serial loader, and JTAG troubleshooting |
| [BOOT_SEQUENCE.md](Guides/BOOT_SEQUENCE.md) | Reset sources, cold vs. warm boot, slot scan, and reset matrix verification |
| [SLOT_ARCHITECTURE.md](Guides/SLOT_ARCHITECTURE.md) | Apple //e slot layout rationale and the machine profile specification |
| [CPU_FREEZE_HANDOFF.md](Guides/CPU_FREEZE_HANDOFF.md) | Rev 1 RESB solder-joint post-mortem (closed 2026-11-03; kept for reference) |

## 3. Designs (`Designs/`)
- [debugger_design.md](Designs/debugger_design.md) — Hardware in-circuit debugger (`q2e_developer`, a profile with `"debugger": true`) architecture and protocol.

## 4. Reports (`Reports/`)
- [Apple IIe fidelity TODO.md](Reports/Apple%20IIe%20fidelity%20TODO.md) — Static //e core fidelity audit, verification coverage, and remaining TODOs.
- [Attract mode stalls.md](Reports/Attract%20mode%20stalls.md) — Total Replay attract-mode stall investigation (`gaming` profile).

## 5. Datasheets (`Datasheets/`)
Component datasheets, Tang Primer 20K SOM/Dock schematics, pinouts, and KiCad footprint references.
