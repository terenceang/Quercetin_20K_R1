# ROM dumps — supply yours here

The Apple //e ROMs are Apple copyright and are not in the repository
(`Machine/ROMs/*` is gitignored except this file). Drop your binary dumps
under this folder tree, then build: `Code/RTL/tools/build.ps1` converts
them into the `.hex` artifacts the gateware reads (`Code/RTL/roms/`) and
validates them against the SSOT, `Code/RTL/tools/roms.csv` — line count and
CRC32 of the known-good dump — failing with a specific message if a dump
is missing or is not the documented ROM.

Recommended source: the Apple II Documentation Project's //e ROM mirror,
<https://mirrors.apple2.org.za/Apple%20II%20Documentation%20Project/Computers/Apple%20II/Apple%20IIe/ROM%20Images/>
— it uses the filenames below verbatim, so the dumps drop in with no
renaming.

Folder layout:

| Folder | Holds |
|---|---|
| `System/Enhanced/` | Enhanced //e motherboard ROMs (1984/1985) |
| `System/Original/` | Original (non-Enhanced) //e motherboard ROMs (1982) |
| `Keyboard/` | Keyboard encoder ROMs (Dvorak / international variants) |
| `Cards/` | Slot-card firmware: Disk II, Thunderclock Plus, Super Serial, Mouse, Grappler+, SoftCard mapping PROM |
| `Diagnostic/` | The 1983 Apple //e Diagnostic **Card** firmware pair (card hardware, not a machine ROM set) |
| `PAL/` | Motherboard PAL/HAL logic equations and JEDEC fusemaps (TMG, HAL16R8 — reference only) |

## Required for the default (`enhanced`) build

| Dump file | Contents |
|---|---|
| `System/Enhanced/Apple IIe Enhanced ROM Pages C0-DF - 342-0304-A - 1984.bin` | Enhanced //e CD ROM (`$C000-$DFFF`) |
| `System/Enhanced/Apple IIe Enhanced ROM Pages E0-FF - 342-0303-A - 1984.bin` | Enhanced //e EF ROM (`$E000-$FFFF`) |
| `System/Enhanced/Apple IIe Enhanced Video ROM - 342-0265-A - US 1983.bin` | Enhanced //e character ROM (US, 4 KB) |
| `Cards/Apple Disk II 16 Sector Interface Card ROM P5 - 341-0027.bin` | Disk II boot ROM for slot 6 (`$C600`) |
| `Cards/Thunderclock Plus ROM.bin` | Thunderclock Plus card firmware |
| `Cards/Apple Super Serial Card ROM - 341-0065-A.bin` | Super Serial Card ROM for slot 1: 2 KB at `$C800-$CFFF`, `$C100` page from offset `$700` (`PR#1`/`IN#1`, ProDOS slot detection) |
| `Cards/Apple II Mouse Card ROM - 342-0270-C.bin` | Apple II Mouse Interface Card ROM (342-0270-C) for slot 4/2: 2 KB banked in 8x256 B pages |
| `Cards/Grappler Plus ROM - 3.2.bin` | Orange Micro Grappler+ Parallel Printer Interface ROM v3.2 for slot 1/2: 4 KB banked (`$Cs00`/`$C800`) |
| `Cards/PCPI Appli-Card ROM v9.bin` | PCPI Appli-Card Z-80 Boot ROM v9 (2 KB 2716 EPROM, mapped at Z-80 `$0000-$07FF`) |

## ROM sets

`build.ps1 -RomSet <name>` (or `gen_roms.py --set <name>`) picks one; the
default is `enhanced`. A set is a named, CRC32-validated composition of
the dumps below. Adding another Apple original set is one `set` row in
`Code/RTL/tools/roms.csv` — no RTL change: the 16 KB BRAM takes any bytes.

| Set | Composition |
|---|---|
| `enhanced` (default) | `System/Enhanced/` CD + EF + US character ROM — the machine's normal firmware |
| `enhanced-uk` | Same Enhanced CD + EF + UK character ROM (`#` renders as `£`) |
| `enhanced-de` | Same Enhanced CD + EF + German character ROM |
| `original` | `System/Original/` CD + EF + US character ROM — the 1982 non-Enhanced set |
| `original-uk` | Same Original CD + EF + UK character ROM |
| `original-de` | Same Original CD + EF + German character ROM |

Verify a set end to end with `Tools/rom_matrix.py` — it rebuilds, checks the
synthesized netlist really carries that set's ROMs
(`Code/RTL/tools/check_bitstream_roms.py`), loads it, and asks the //e to checksum the
ROM it is executing. See `Documents/Guides/BUILDING.md` §7.

The Enhanced variants (`enhanced`, `enhanced-uk`, `enhanced-de`) all use the
same two system-ROM dumps; only the 4 KB character ROM changes:

| Dump file | Set | Contents |
|---|---|---|
| `System/Enhanced/Apple IIe Enhanced Video ROM - 342-0265-A - US 1983.bin` | `enhanced` | Enhanced US character ROM (4 KB) |
| `System/Enhanced/Apple IIe Enhanced Video ROM - 342-0273-A - US-UK.bin` | `enhanced-uk` | Enhanced UK character ROM; the first 4 KB is the 4 KB image |
| `System/Enhanced/Apple IIe Enhanced Video ROM - 342-0275-A - US-DE.bin` | `enhanced-de` | Enhanced German character ROM; the first 4 KB is the 4 KB image |

The Original variants (`original`, `original-uk`, `original-de`) likewise
share one system-ROM pair and swap the character ROM:

| Dump file | Set | Contents |
|---|---|---|
| `System/Original/Apple IIe ROM Pages C0-DF - 342-0135-A - 1982.bin` | all Original | Original //e CD ROM (`$C000-$DFFF`) |
| `System/Original/Apple IIe ROM Pages E0-FF - 342-0134-A - 1982.bin` | all Original | Original //e EF ROM (`$E000-$FFFF`) |
| `System/Original/Apple IIe Video ROM - 342-0133-A - US 1982.bin` | `original` | Original US character ROM (4 KB) |
| `System/Original/Apple IIe Video ROM - 341-0160-A - US-UK.bin` | `original-uk` | Original UK character ROM; first 4 KB |
| `System/Original/Apple IIe Video ROM - 341-0161-A - US-DE 1982.bin` | `original-de` | Original German character ROM; first 4 KB |

The `original` family is the firmware the 1983 Diagnostic Card was written
to test (PRD 18.3 item 1): the card's E3/E5 checksums date from 1983, so they
predate the Enhanced pair (see `Diagnostic/README.md`).

### The Diagnostic Card is not a machine ROM set

`Diagnostic/` holds the 1983 Apple //e Diagnostic **Card** firmware
(`077-0026` lower, `077-0027` upper). It is deliberately *not* a `-RomSet`
option, because it is card hardware, not motherboard firmware:

- The pair takes over `$D000-$FFFF` and pages **itself** out through the
  language card switches (`$C080-$C08F`) to reach the memory and the
  motherboard ROMs underneath. Those are the only paging controls either
  image touches; no private card register appears in either dump.
- It enters from the reset vector in the upper ROM (`$FFFC` = `$FA62`),
  runs the stock //e init sequence, then `$FA81: JMP $D000` into the lower
  ROM. The CPU test at `$E4E6` falls into `$E7DD` when it fails, which rings
  the bell, prints `MICROPROCESSOR IS BAD` and ends `$E7F0: JMP $87F0` into
  uninitialized RAM. Baked in as a machine ROM the overlay cannot page, so the
  test cannot pass and that wild run paints the deterministic garbage recorded
  in `Tools/rom_matrix.py`'s history; the CPU then ignores every key.
- A slot ROM at `$C100-$C7FF` is **not** needed for entry (control arrives
  through `$FFFC`), and one card-local RAM port is documented nowhere: the
  memory test the images announce is `$D000-$FFFF`, which on a //e is the
  language card's RAM.

The dumps remain in `Diagnostic/` as references, like the Disk II P6 ROM:
they are evidence and spare parts, not build inputs. `gen_roms.py` rejects
`--set diag` with an explicit unknown-set error. Emulating the card itself
(the `$D000-$FFFF` overlay and its paging) is kept in view as PRD 18 item 18;
fingerprints, verified layout and the open questions are in
[`Diagnostic/README.md`](Diagnostic/README.md).


## Spares and references (not build inputs)

| Dump | Size | Contents |
|---|---|---|
| `System/Enhanced/Apple IIe Enhanced ROM Pages C0-FF - 342-0349-B - 1985.bin` | 16 KB | Single-chip Enhanced //e ROM — byte-identical to the 342-0304-A + 342-0303-A pair above (CRC32 `1d70b193`); an alternative one-EPROM source |
| `Keyboard/Apple IIe Keyboard ROM - 341-0151-A - US-DE 1982.bin` | 2 KB | Keyboard encoder ROM, original //e |
| `Keyboard/Apple IIe Keyboard ROM - 341-0132-A - US-DE 1983.bin` | 2 KB | Keyboard encoder ROM, original //e (later revision) |
| `Keyboard/Apple IIe Keyboard ROM - 342-0132-C - US-Dvorak 1983.bin` | 2 KB | Keyboard encoder ROM, Dvorak |
| `Keyboard/Apple IIe Enhanced Keyboard ROM - 341-0132-D - US-Dvorak 1984.bin` | 2 KB | Keyboard encoder ROM, Enhanced Dvorak |
| `Cards/Apple Disk II 16 Sector Interface Card ROM P6 - 341-0028.bin` | 256 B | Disk II state-sequencer ROM; not CPU-visible, the gateware implements the sequencer in logic (`src/disk2/disk2_card.v`) |
| `Cards/softcard3.rom` | 256 B | Apple /// SoftCard mapping PROM — evidence for decision 31 (the slot-5 card is the Apple II one, not this) |
| `Diagnostic/Apple IIe Diagnostic ROM Lower - 077-0026.bin` | 8 KB | Apple //e Diagnostic **Card** (1983), Lower ROM (socket U11 → `$D000`): overlay test code; only the lower 4 KB of the chip is populated. CRC32 `b420ae74`. Archive name: `077-0026 U11.BIN`. Reference only — see `Diagnostic/README.md` |
| `Diagnostic/Apple IIe Diagnostic ROM Upper - 077-0027.bin` | 8 KB | Apple //e Diagnostic **Card** (1983), Upper ROM (socket U9 → `$E000-$FFFF`): reset vector + the `//e DIAGNOSTICS` menu (processor/ROM/RAM/charset/keyboard/video/speaker/colors). CRC32 `8aa65472`. Archive name: `077-0027 U9.BIN`. Reference only — see `Diagnostic/README.md` |
| `Cards/Mockingboard D ROM.bin` | 2 KB | Firmware *inside* the Mockingboard **D** — the Apple //c's external serial-port sound box, not a slot card. `(C)1984 SMSP`, CRC32 `277b1813`. Reference only; see below |
| `Cards/grappler_plus_1.1_1982.bin` | 4 KB | Earlier Orange Micro Grappler+ ROM (v1.1, 1982); builds use v3.2 above |
| `Cards/buffered_grappler_8048.bin` | 1 KB | Buffered Grappler+ onboard 8048 microcontroller firmware (reference only) |
| `PAL/` | — | Apple //e motherboard HAL16R8 / TMG (`341-0170A` PAL16R8) ABEL equations and `.jed` fusemap (reference only) |

### The Mockingboards carry no card ROM — the one "Mockingboard" ROM dump is the //c box

The slot cards (A, B, C) have **no option ROM**. They are discrete logic on the
bus: software finds the card by timing the 6522's `T1` counter across two
`T1C-L` reads (6 cycles on a //e, benched in `Code/RTL/sim/tb_mockingboard.v`)
and then talks `$C400-$C4FF`. So there is no Mockingboard firmware to dump,
nothing to add to `roms.csv`, and no card-ROM window in the gateware to put one
in (PRD 07 §7.2).

`Mockingboard D ROM.bin` is the **D**, a different product: the 1985 external
box that hangs off an Apple //c serial port, which is also why it ships *two
driver disks* instead of firmware on the bus. It is not bus- or
software-compatible with the slot cards (the comp.sys.apple2 FAQ: "its drivers
are very different from the slot I/O of the other MockingBoards",
<https://www.faqs.org/faqs/apple2/faq/part19/>), and MAME only added it in 0.232,
as an `rs232` device. The dump matches, by name and size, the Apple II
Documentation Project's only Mockingboard ROM
(`…/Audio/Sweet Microsystems Mockingboard/ROM Images/Mockingboard D ROM.bin`,
2 KB); that collection carries the D's driver software too
(`Disk Images/Mockingboard D - Disk 1.dsk`, `… Disk 2.dsk`).

It is not an option ROM in form either: offset 0 is the copyright banner, not
the `$Cn00` page-count/entry byte an option ROM starts with, and a disassembly
sweep finds no reference into the `$C0xx` soft-switch page or the `$C4xx` card
page — it is the box's own controller firmware, addressed around `$F800-$FFFF`.
Keep it as a reference; it changes no build.

### Which ROM is proven where

Nothing Apple is in the firmware or the bitstream any more (PRD decision 58).
`Tools/flash_bundle.py` checks each dump's CRC against `roms.csv` before it
uploads it to the board's SPIFFS, and Copper checks it again at every boot
before staging it into the FPGA. The Copper-side screen renderer
(`a2_screencap.c`) uses the same `apple2e_char.rom` from SPIFFS, so the Web UI
screenshot now follows the ROM set too (a UK set shows `£`).

`Code/RTL/tools/check_bitstream_roms.py` and `Tools/rom_matrix.py`'s netlist step proved
a ROM by finding it in the synthesized BSRAM `INIT_RAM`; the bitstream no
longer holds one, so that step no longer applies. The CPU-side checks (the //e
checksums the ROM it executes) still do.
