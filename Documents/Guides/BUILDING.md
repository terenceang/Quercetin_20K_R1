# Building and first boot (fresh clone, Rev 1 board)

You have just cloned this repository and you have a Rev 1 mainboard with a
Tang Primer 20K SOM and an ESP32-S3 fitted. This guide takes you from clone
to an Apple //e booting on HDMI. It does not replace the deep references:
flashing paths and JTAG are [PROGRAMMING.md](PROGRAMMING.md), the serial
console is `Code/Firmware/README.md` §5, and the ROM supply rules are
`Machine/ROMs/README.md` and `Code/RTL/roms/README.md`.

Do the steps in order. The active branch is `rev1`, the release line. `rev1-developer` is the same
machine plus the hardware debugger (FPGA `q2e_developer`, firmware
`esp32-s3-wroom-1-n16r8-developer`); use it only when you are working on the debugger itself.
Everything below builds the release pair.

## 0. Prerequisites

| Tool | Why | Notes |
| :--- | :--- | :--- |
| Windows 10/11 | the build and flash tooling is Windows-first | |
| [Gowin EDA](https://www.gowinsemi.com/en/support/home/) **V1.9.12.04** | synthesises the FPGA bitstream (`gw_sh`) | `build.ps1` finds `gw_sh` on `PATH`, else falls back to `C:\Gowin\Gowin_V1.9.12.04_x64\IDE\bin\gw_sh.exe` |
| [PlatformIO Core](https://docs.platformio.org/en/latest/core/installation.html) (`pio`) | builds and flashes the ESP32-S3 firmware | its bundled Python is what the flash/smoke tools are run with |
| Python 3 | ROM generation and the SSOT check | any on `PATH`; `build.ps1` falls back to the PIO Python |
| Git | to clone | |
| USB-C cable | ESP32 flashing (CH340C) and the FPGA serial loader | |
| MicroSD card | disk images | FAT32 or exFAT |
| Node.js + npm | only if you want to touch the Web UI | step 8 |

## 1. Clone

```powershell
git clone <repo-url> Quercetin_20K
cd Quercetin_20K
git checkout rev1
```

A fresh clone has **no ROMs and no disk images** - they are Apple/community
copyright and are gitignored. The next steps supply them.

## 2. Supply the ROM dumps (required)

Drop your binary dumps into **`Machine/ROMs/`** - that is the only place
user ROMs ever go; never create or edit files in `Code/RTL/roms/` (those
are generated). Dumps are organised by role. The easiest source is the
Apple II Documentation Project's //e ROM mirror
(<https://mirrors.apple2.org.za/Apple%20II%20Documentation%20Project/Computers/Apple%20II/Apple%20IIe/ROM%20Images/>):
it uses these filenames verbatim, so nothing needs renaming. The exact
paths the build expects:

| Dump file (under `Machine/ROMs/`) | What it is |
| :--- | :--- |
| `System/Enhanced/Apple IIe Enhanced ROM Pages C0-DF - 342-0304-A - 1984.bin` | Enhanced //e CD ROM |
| `System/Enhanced/Apple IIe Enhanced ROM Pages E0-FF - 342-0303-A - 1984.bin` | Enhanced //e EF ROM |
| `System/Enhanced/Apple IIe Enhanced Video ROM - 342-0265-A - US 1983.bin` | Enhanced //e character ROM |
| `Cards/Apple Disk II 16 Sector Interface Card ROM P5 - 341-0027.bin` | Disk II boot ROM |

| Folder | Holds |
| :--- | :--- |
| `System/Enhanced/` | Enhanced //e motherboard ROMs (1984/1985) |
| `System/Original/` | Original non-Enhanced //e motherboard ROMs (1982) |
| `Keyboard/` | Keyboard encoder ROMs (Dvorak / international) |
| `Cards/` | Slot-card firmware (Disk II, Thunderclock Plus, Super Serial, Mouse, Grappler+, SoftCard mapping PROM) |
| `Diagnostic/` | The 1983 //e Diagnostic **Card** firmware pair (card hardware, not a machine ROM set) |

You must obtain these yourself - they are Apple copyright and are not
distributed with the project. `Machine/ROMs/README.md` lists every dump: the
six buildable sets and the character ROM each one uses, plus the spares
(keyboard ROMs, Disk II P6, the Diagnostic Card pair) that no set needs.

Alternative firmware is a build flag, not a file edit: `build.ps1 -RomSet
original` boots the 1982 non-Enhanced set, and `-RomSet enhanced-uk` /
`-RomSet original-de` (etc.) swap the 4 KB character ROM for the UK / German
glyph set. `enhanced` is the default; the full list is in
`Machine/ROMs/README.md`. The 1983 Diagnostic Card pair under `Diagnostic/`
is card hardware - a `$D000-$FFFF` ROM overlay that pages itself out to test
the machine - not a machine-ROM set, so it is not a `-RomSet` option (evidence
and open questions: `Machine/ROMs/Diagnostic/README.md`).

You do not convert anything by hand: `build.ps1` generates the `.hex` files
into `Code/RTL/roms/` from these dumps and validates **only the ROMs required
by the selected profile** (motherboard ROMs plus any active card ROMs per the
`card` column in `Code/RTL/tools/roms.csv`) — line count and the CRC32 of the
known-good ROM. You can also check what a profile needs ahead of time with
`python Tools/slot_profile.py check-roms <profile>` (or `info <profile>`). A
missing, wrong-size or wrong-variant dump **fails the build before synthesis**
with a message saying exactly which file to drop where. So if step 3 complains
about ROMs, this table is the fix.

## 3. Build the FPGA bitstream (Silicon)

From the repository root (defaults to `-Profile core`; checks that Gowin EDA `gw_sh` is available first):

```powershell
powershell -File Code/RTL/tools/build.ps1 -Top q2e -Profile core
```

This generates the ROM artifacts from your dumps, runs synthesis and
place-and-route (`Code/RTL/impl/pnr/q2e.fs`), and then **gates timing
itself**: `gw_sh`'s exit code is not trusted, so the script fails on any
ERROR line, any negative setup slack or any hold violation, and deletes
the bitstream so a failed build cannot be flashed. Success ends with
`bitstream: Code/RTL/impl/pnr/q2e.fs`.

Other images (`-Top selftest`, `selftest_sig_gen`, `cpu_min`) and which
one pairs with which firmware are in [PROGRAMMING.md](PROGRAMMING.md)
§1.1.

## 4. Build and flash Copper (ESP32-S3)

```powershell
cd Code/Firmware
C:\Users\teren\.platformio\penv\Scripts\pio.exe run -e esp32-s3-wroom-1-n16r8
C:\Users\teren\.platformio\penv\Scripts\pio.exe run -e esp32-s3-wroom-1-n16r8 -t upload --upload-port COM49
```

`COM49` is this bench's port; use whatever Windows assigned to the board's
CH340C USB-C port (check Device Manager). Flashing the firmware works
regardless of the JP1 setting. The serial console afterwards is:

```powershell
C:\Users\teren\.platformio\penv\Scripts\pio.exe device monitor -p COM49 -b 115200
```

An unrecognized line is ignored with a warning; use `type <text>` to send
keystrokes to the //e - see `Code/Firmware/README.md` §5 for the command list.

## 5. Write the bitstream to the SOM flash (persistent)

The FPGA boots from the SOM's SPI flash every power-up, so for a machine
you will use, flash persistently (this needs the normal firmware from step
4 - both firmwares include the serial loader):

```powershell
cd <repo root>
C:\Users\teren\.platformio\penv\Scripts\python.exe Tools/fpga_sram_load.py Code/RTL/impl/pnr/q2e.fs COM49 --flash
```

**JP1 must be on 1-2** for the ESP32 JTAG path (ignore the silkscreen - it
is swapped on Rev 1; [PROGRAMMING.md](PROGRAMMING.md) §2 has the real
table). Takes ~16 s (erase + program + verify + reboot).

SRAM-only load (same command without `--flash`) is for quick tests and is
**lost at power-off**. Two traps from [PROGRAMMING.md](PROGRAMMING.md)
§1.1:

- A power cycle always returns the FPGA to the flash image - "it worked
  yesterday, blank today" usually means someone SRAM-loaded.
- A fresh SRAM-loaded `q2e` image holds the CPU in reset until Copper's
  boot sequence releases it. Judge a `q2e` change through a real boot:
  use `--flash`.

## 6. Prepare the MicroSD and boot

1. Put disk images in a **`Disks/`** folder on the card: `.woz`/`.dsk`
   floppies for slot 6, `.hdv`/`.2mg`/`.po` ProDOS volumes for slot 7.
2. The one-click presets expect these names in `Disks/`:
   `TotalReplay.hdv` (slot 7 hard disk), `DOS33.woz` and
   `ProDOS_2_4_2.woz` (slot 6 floppies).
3. Insert the card, power on, open the serial console (step 4) and check
   the board:

   ```text
   status
   disks
   boot totalreplay
   ```

   `mount`/`unmount` choices persist in `A2CONFIG.TXT`. The //e boots S7D1
   first, then S6D1, then the prompt. There is also a web UI and REST API
   on port 80 - see `Code/Web/README.md`.

On every boot, read the disk lines in the ESP32 serial log, not just the
screen; a healthy log includes
`JTAG IDCODE 0x0000081B: GW2A-18 found` ([PROGRAMMING.md](PROGRAMMING.md)
§5.3 lists the bad readings and their causes).

If the machine does not reach the disk, read [BOOT_SEQUENCE.md](BOOT_SEQUENCE.md)
first: it separates a cold start from the //e's warm-start path (RESET after
DOS has run is *not* a reboot), gives the slot-scan signature bytes, and lists
the boot checks that a timing-clean bitstream can still fail.

## 7. Verify

```powershell
C:\Users\teren\.platformio\penv\Scripts\python.exe Tools/board_smoke.py COM49 --expect-drives s7d1,s6d1
```

Checks status, screen text and mounted drives over the same API the Web UI
uses; exits non-zero on failure. Other bench tools: `test_api.py` (USB vs
HTTP parity), `test_transfer.py`, `test_wifi.py`, `test_screencap.py`.
One COM port, one owner: close `pio device monitor` before running any
transfer tool - a held port looks like a dead board.

### Prove the RTL is ROM-agnostic: the ROM matrix

Each ROM set is baked into the FPGA's BSRAM at synthesis, so proving a set
means checking the bitstream really holds it, rebuilding, loading it into SRAM,
and asking the //e for a checksum over the ROM it is actually executing. One
command does all of it:

```powershell
C:\Users\teren\.platformio\penv\Scripts\python.exe Tools/rom_matrix.py COM49
```

For each set it runs `build.ps1 -RomSet <set>`, verifies the synthesized
netlist with `check_bitstream_roms.py`, loads the bitstream with
`fpga_sram_load.py`, runs `board_smoke.py` with the BASIC assertions below, and
saves a PNG.

Two of the checks run on the //e itself, because the CPU fetches the system ROM:

| Row | BASIC | Why it can only pass on the right ROM |
|---|---|---|
| `$E006` byte | `PRINT ABS(PEEK(57350)-85)*7+1111` | First byte of the EF ROM is `$C4` (Enhanced) vs `$00` (Original), so the answer is `1888` vs `1706` |
| whole ROM | `FOR I=53248 TO 65535: S=S+PEEK(I): NEXT: PRINT S` | Sums all 12 KB of `$D000-$FFFF` (CD upper half + EF) as the CPU fetches it, so a shifted, truncated or wrongly-page-swapped image fails |

The **character** ROM cannot be proven that way: nothing running on the //e can
read it, it only drives the video generator. Nor does the screenshot help - the
FPGA never sends pixels. `a2_screencap.c` reads VRAM over the SPI link and
re-renders the frame *on the ESP32* from the character ROM it was flashed with
(`/spiffs/roms/apple2e_char.rom`, PRD decision 58). So
`check_bitstream_roms.py` proves the character ROM where it actually lives:

```powershell
C:\Users\teren\.platformio\penv\Scripts\python.exe Tools\check_bitstream_roms.py
```

Gowin bakes every `initial $readmemh(...)` into the netlist as BSRAM
`INIT_RAM_xx` parameters, and the bitstream is generated from that netlist. The
tool reassembles both ROMs from those parameters - the 16 KB system ROM is
bit-sliced across eight 1-bit BSRAMs, the 2 KB character ROM is one 8-bit BSRAM
- and compares them byte for byte with the generated `.hex`. A stale font, a
wrong `-RomSet` or a half-loaded image fails there in seconds.

Measured on the Rev 1 board:

| Set | ROM CRC (16 KB) | char CRC | `$E006` answer | `$D000-$FFFF` sum | Result |
|---|---|---|---|---|---|
| `enhanced` (default) | `1d70b193` | `2651014d` | 1888 | 1565496 | PASS 10/10 |
| `enhanced-uk` | `1d70b193` | `dda11653` | 1888 | 1565496 | PASS 10/10 |
| `enhanced-de` | `1d70b193` | `1d253ca6` | 1888 | 1565496 | PASS 10/10 |
| `original` | `281592e5` | `816a86f1` | 1706 | 1567271 | PASS 10/10 |
| `original-uk` | `281592e5` | `7a9a91ef` | 1706 | 1567271 | PASS 10/10 |
| `original-de` | `281592e5` | `0d72f153` | 1706 | 1567271 | PASS 10/10 |

The localized rows share the system ROM with their base set (same CRC, same
answers) and differ only in the 4 KB character ROM - which is exactly what the
netlist check pins down.

The checksum starts at `$D000`, not `$C000`: reading `$C080-$C08F` during
an ascending scan switches language-card RAM over `$D000-$FFFF`, and the
BASIC interpreter (running from ROM there) executes garbage. `$C000-$C0FF`
is I/O and `$C100-$CFFF` is slot/expansion ROM from cards, so neither is
part of the motherboard image the CPU reads.

The `Diagnostic/` pair is **not** in the matrix - it is card hardware with
a `$D000-$FFFF` overlay that pages itself out to test the machine, not a
machine ROM set. See `Machine/ROMs/Diagnostic/README.md` for the evidence.


## 8. If something looks wrong

- "The board is dead" is usually one of: port held by another process,
  SRAM-only image lost at power-cycle, image/firmware mismatch, or a disk
  `A2CONFIG.TXT` names that fails to mount. Work the cheap checks first.
- To judge the *hardware* on a fresh board, flash the proven release
  files, not a rebuild: `Release/q2e_2026-11-11.fs` +
  `Release/q2e_esp32_merged_2026-11-11.bin` for the //e, and
  `Release/selftest_fpga_2026-11-01.fs` +
  `Release/selftest_esp32_merged_2026-11-01.bin` for the self-test (a
  rebuilt selftest is not equivalent - `Release/README.md` explains which
  dates count). [SELFTEST.md](SELFTEST.md) interprets the self-test results.
- JTAG, JP1 and cable paths: [PROGRAMMING.md](PROGRAMMING.md) §2-§5 and
  §8.

## 9. Making changes

- Touched pins, partitions or the SPI protocol? `python Tools/check_ssot.py`
  must pass - it gates commits.
- Web UI change: `cd Code/Web; npm run dev` for iteration, then
  `npm run export` **and rebuild + reflash Copper** - the UI ships inside
  the ESP32 flash image, and this is the most-skipped step.
