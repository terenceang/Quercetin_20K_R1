# Apple //e Peripheral Slot Architecture & Default Profile Specification

**Document:** Quercetin //e 20K Slot Architecture Research & Profile Justification  
**Location:** `Documents/Guides/SLOT_ARCHITECTURE.md`  
**Status:** Approved Architectural Baseline  
**Target Hardware:** Quercetin //e 20K (Rev 1 Mainboard: GW2A-18 FPGA + W65C02S CPU + ESP32-S3 MCU)  
**Date:** November 2026  

---

## 1. Executive Summary

> **Note:** `default.json` was retired on 2026-11-18 in favour of five read-only factory presets (`core`, `cpm`, `diagnostic`, `gaming`, `gui`) plus custom user profiles built with `Tools/slot_profile.py` (`python Tools/slot_profile.py info`). The slot conventions below remain the architectural reference for how cards are assigned across all profiles.

This document details the peripheral slot architecture of the Quercetin //e 20K (Q2e) and provides the technical, historical, and architectural justification for the canonical slot layout:

The slot layout in `default.json` represents the optimal, historically authentic, and conflict-free configuration achievable on an Apple //e system:

| Slot | Device | Module / Chip | Memory Mappings | Primary Function |
| :---: | :--- | :--- | :--- | :--- |
| **Slot 1** | **Orange Micro Grappler+** | Parallel printer latch + 4KB ROM | `$C090`–`$C09F`, `$C100`–`$C1FF`, `$C800`–`$CFFF` | Printer port (`PR#1`), captured by Copper |
| **Slot 2** | **Super Serial Card (SSC)** | 6551 ACIA + 2KB ROM | `$C0A8`–`$C0AB`, `$C200`–`$C2FF`, `$C800`–`$CFFF` | Wi-Fi Telnet modem (`IN#2`/`PR#2`) |
| **Slot 3** | **RamWorks III 1MB** | Auxiliary RAM Controller | `$C073` Latch, `$C300`–`$C3FF` internal ROM | Motherboard invariant (80-col & 1MB Extended RAM) |
| **Slot 4** | **Mockingboard C** | Dual AY-3-8910 + SSI-263 + Votrax SC-01 | `$C400`–`$C4FF` | Authentic 6-channel stereo music & speech synthesis |
| **Slot 5** | **Microsoft Z-80 SoftCard** | T80s Z-80 CPU Core | `$C500` Softswitch | CP/M 2.2 processing & terminal applications |
| **Slot 6** | **Disk II Floppy Controller** | Dual-Drive State Machine | `$C0E0`–`$C0EF`, `$C600`–`$C6FF` | Dual 5.25" floppy disk emulation (`PR#6`) |
| **Slot 7** | **ProDOS Hard Disk** | 32 MB Block Device | `$C0F0`–`$C0FF`, `$C700`–`$C7FF`, `$C800`–`$CFFF` | Instant autoboot dual 32 MB hard disk volumes (`PR#7`) |

**Core Conclusion:**  
No cards need to be moved. The `default` configuration avoids all historical hardware dilemmas, guarantees 100% binary compatibility with arcade audio and CP/M, ensures seamless autoboot priority for hard drives with floppy fallback, and preserves motherboard 80-column invariants.

---

## 2. Historical Apple II Slot Layout & Hardware Constraints

On the Apple II architecture, expansion cards communicate with the 6502 bus via three decoded address regions and shared control lines:

1. **Slot I/O Space (`$C080 + 16·s` to `$C08F + 16·s`):**  
   Each physical slot $s \in [1..7]$ is assigned 16 dedicated I/O bytes activated by the `/DEVICE_SELECT` strobe.
2. **Slot ROM Space (`$Cs00` to `$CsFF`):**  
   Each physical slot is assigned 256 bytes of local expansion ROM activated by the `/IO_SELECT` strobe.
3. **Expansion ROM Space (`$C800` to `$CFFF`):**  
   A 2 KB memory window shared across all slots via the `/IOSTROBE` line. By Apple convention, a card claiming `$C800` activates its internal latch upon an access to `$Cs00`, and releases the bus upon an access to `$CFFF`.
4. **Scratchpad Screen Holes (`$0478 + s` to `$07F8 + s`):**  
   Eight bytes in Text/Lo-Res Page 1 ($0400–$07FF) reserved for peripheral card state (e.g. mouse coordinates, serial registers).
5. **Autostart ROM Scan Order:**  
   The Apple //e Autostart ROM scans slots in reverse numerical sequence: **Slot 7 $\to$ Slot 6 $\to$ Slot 5 $\to$ Slot 4 $\to$ Slot 3 $\to$ Slot 2 $\to$ Slot 1**. The first slot presenting a valid bootable ROM signature takes over execution.

---

## 3. Detailed Justification for the `default` Profile Arrangement

### 3.1 Slot 1: Orange Micro Grappler+ (Printer)
* **Historical Precedent:** Slot 1 was the universal printer port across Apple DOS 3.3, ProDOS, AppleWorks, and Pascal. Software conventions universally associate `PR#1` with printer output.
* **Q2e Integration:** `grappler.v` latches the parallel data and Copper collects it over the SPI link (`printer.c`).
* **Justification:** A printer card in Slot 1 is what `PR#1` and every application's printer setup expect.

### 3.2 Slot 2: Super Serial Card (Modem)
* **Historical Precedent:** Slot 2 was canonically used for modems and serial communications (`IN#2`/`PR#2`); comms programs default to it.
* **Q2e Integration:** Silicon's 6551 ACIA (`ssc.v`) connects to Copper's virtual Hayes AT modem and Telnet client (`ssc_modem.c`), so vintage BBS systems are reachable over Wi-Fi.
* **Clock:** every shipped profile uses the No-Slot Clock (`nsc`) under the motherboard ROM, so Slot 2 is free for the modem. ProDOS needs `NS.CLOCK.SYSTEM` on the boot disk to read it, and GEOS needs its `NoSlot Clock` driver (see decision 64). The driverless ProDOS RTC Auto-Patch (`prodos_clk_patch`) remains selectable per profile.
* **Alternatives:** the SSC may be built into Slot 1 instead, and Slot 2 can hold the AppleMouse, Thunderclock Plus or Grappler+ (`Tools/slot_profile.py` lists what each slot permits).

### 3.3 Slot 3: RamWorks III 1MB (Motherboard Auxiliary Invariant)
* **Critical Apple //e Constraint:** In the original Apple ][ and ][+, Slot 3 held external 80-column cards (e.g. Videx Videoterm). On the Apple //e, Apple moved the 80-column and extended memory logic to an internal **Auxiliary Slot** and routed `$C300`–`$C3FF` to motherboard ROM via softswitch `INTC3ROM`. Placing any peripheral card in Slot 3 creates severe bus contention with the built-in 80-column display and memory management.
* **Justification:** Quercetin //e treats Slot 3 strictly as the Auxiliary Memory Slot, housing the 1MB RamWorks III controller ($C073 banking across DDR3). It is an architectural invariant and must never host standard peripheral cards.

### 3.4 Slot 4: Mockingboard C (Sound & Speech Synthesizer)
* **The Slot 4 Contention:** Both Sweet Micro Systems (Mockingboard) and Apple Computer (Apple II Mouse Card) originally designated Slot 4 as their default location.
* **Why Mockingboard Wins in `default`:**
  1. **Hardcoded Software Routines:** Dozens of iconic Apple II games (*Ultima IV*, *Ultima V*, *Skyfox*, *Zaxxon*, *Night Flight*, *Thunder Bombs*, *Lancaster*, *Willy Byte*) contain timing-sensitive assembly routines hardcoded to address `$C400`–`$C40F`. If the Mockingboard is moved out of Slot 4, these game audio engines fail completely.
  2. **Specialized GUI Profile for Mouse:** Mouse-driven applications (*MousePaint*, *Dazzle Draw*, *GEOS*, *Catalyst*) adhere to the Pascal 1.1 protocol and can dynamically scan for mouse signatures, or are run under the dedicated `gui` profile where the Apple Mouse Card resides in Slot 4.
  3. **Out-of-the-Box Experience:** A default Apple //e reproduction should boot into rich 6-channel stereo music and speech when running game disks without requiring profile changes.

### 3.5 Slot 5: Microsoft Z-80 SoftCard
* **Historical Precedent:** Microsoft originally targeted Slot 4 on the Apple ][+, but Apple //e users universally placed the Z-80 SoftCard in **Slot 5** because Slot 3 was aux and Slot 4 was occupied by audio or mouse hardware.
* **Software Standard:** The standard Microsoft CP/M 2.2 distribution for the Apple //e directly probes and operates with the SoftCard in Slot 5 (`$C500`).
* **Justification:** Slot 5 isolates the Z-80 CPU bus master logic from audio and video registers, providing flawless CP/M 2.2 operation without disrupting games or hard disks.

### 3.6 Slot 6: Disk II Floppy Controller
* **Universal Standard:** Since 1978, Slot 6 is the unshakeable home of the Apple 5.25" Disk II controller (`PR#6`).
* **Autostart Scan:** Thousands of copy-protected commercial floppies and DOS 3.3 images expect the drive controller at `$C0E0` and boot ROM at `$C600`.
* **Justification:** Slot 6 is mandatory and immutable.

### 3.7 Slot 7: ProDOS Hard Disk Emulation
* **Autoboot Cascade:** The Apple //e Autostart ROM scans downward starting at **Slot 7**.
* **Instant Boot with Fallback:**
  - With the ProDOS hard disk controller at `$C700`, the machine boots instantly into the mounted 32 MB ProDOS volume (e.g. *Total Replay* with 400+ games) upon power-up or cold reset.
  - If no hard disk volume is mounted, or if the drive is unformatted, the boot ROM gracefully drops through to **Slot 6**, immediately booting the floppy in Drive 1.
* **Diagnostic Harness Compatibility:** In the specialized `diagnostic` profile, the 1983 Apple //e Diagnostic Card occupies Slot 7 to assert `/INH` and seize control of the machine at cold boot.
* **Justification:** Placing ProDOS HD in Slot 7 provides the optimal user experience: instant hard drive boot when present, with transparent fallback to floppy booting.

---

## 4. Addressing & Bus Arbitration Matrix

The following table demonstrates the complete absence of address collisions in the `default` profile:

| Slot | Card | I/O Range (`/DEVSEL`) | Slot ROM (`/IOSEL`) | Expansion ROM (`/IOSTROBE`) | Interrupt Line |
| :---: | :--- | :--- | :--- | :--- | :---: |
| **1** | Grappler+ | `$C090`–`$C09F` (Latch/status) | `$C100`–`$C1FF` (256 B) | `$C800`–`$CFFF` (Claimed) | Shared `/IRQ` |
| **2** | SSC | `$C0A8`–`$C0AB` (ACIA) | `$C200`–`$C2FF` (256 B) | `$C800`–`$CFFF` (Claimed) | Shared `/IRQ` |
| **3** | RamWorks | `$C073` (Bank Latch) | `$C300`–`$C3FF` (Internal) | Auxiliary Banking | None |
| **4** | Mockingboard | `$C400`–`$C40F` (VIAs/PSG) | None (Open I/O) | None | Shared `/IRQ` |
| **5** | SoftCard | `$C500` (Z80 Enable) | None | None | None |
| **6** | Disk II | `$C0E0`–`$C0EF` (Steppers) | `$C600`–`$C6FF` (Boot ROM) | None | None |
| **7** | ProDOS HD | `$C0F0`–`$C0FF` (Registers) | `$C700`–`$C7FF` (SmartPort) | `$C800`–`$CFFF` (Claimed) | None |

* **$C800 Arbitration:** Slot 1 (Grappler+), Slot 2 (SSC) and Slot 7 (ProDOS HD) carry expansion ROM code. Arbitration logic in `a2_slots.v` cleanly switches ownership: accessing `$C1xx` assigns `$C800` to the Grappler+, `$C2xx` to the SSC, `$C7xx` to ProDOS HD, and reading `$CFFF` resets the latch to release the window.

---

## 5. Alternatives Considered & Rejected

### Alternative A: Moving Apple Mouse into Slot 4 for `default`
* **Defect:** Displaces Mockingboard C. Breaks audio for *Ultima IV*, *Ultima V*, *Skyfox*, and arcade software hardcoded to `$C400`.
* **Resolution:** Kept in dedicated `gui` profile (Slot 4) or optional Slot 2 assignment.

### Alternative B: Relocating Mockingboard to Slot 5
* **Defect:** Displaces the Z-80 SoftCard. Furthermore, classic games (*Ultima*, *Skyfox*) cannot locate the Mockingboard at `$C500` without software binary hex patches.
* **Resolution:** Mockingboard remains in Slot 4; SoftCard remains in Slot 5.

### Alternative C: Placing ProDOS Hard Disk in Slot 5
* **Defect:** Destroys automated boot priority. Because the ROM scans from Slot 7 downward, a hard disk in Slot 5 would only boot after attempting (and failing) to boot Slot 6 floppies, or would require the user to manually type `PR#5` at every reset.
* **Resolution:** Hard disk remains in Slot 7 for automated hard drive autoboot with floppy fallback.

---

## 6. Summary

The `default` profile configuration of Quercetin //e represents the historical apex of Apple //e hardware configuration. It requires zero compromises, introduces zero bus collisions, maintains optimal FPGA timing closure, and provides maximum out-of-the-box software compatibility.
