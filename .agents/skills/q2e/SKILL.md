---
name: q2e
description: >-
  How to work on the Quercetin //e 20K (Q2e) — the Apple //e clone in this repo (Tang Primer 20K FPGA
  "Silicon" + ESP32-S3 "Copper" + a physical W65C02). Use this skill whenever a task touches this
  project: building or flashing the FPGA bitstream or ESP32 firmware, the React Web UI and its
  export-to-MCU chain, the serial console, the REST API, disk images, the verification tools, or
  diagnosing why the board misbehaves. Triggers even when the user just says "the board", "the //e",
  "Copper", "Silicon", "the clone", or mentions COM49. To pick which FPGA image and ESP32 firmware
  pair belongs to which job, use the q2e-images skill; for KiCad hardware work use the kicad skill.
---

# Working on Quercetin //e 20K (Q2e)

An authentic Apple //e reproduction: the Gowin GW2A-LV18 FPGA ("Silicon") drives a **physical**
WDC W65C02S at 1.023 MHz and renders HDMI; an ESP32-S3 ("Copper") owns storage (MicroSD → DDR3),
Wi-Fi, the RTC, the REST API and the embedded React 19 Web UI; the two talk over a 28.6 MHz SPI
link. Active work happens on the **`rev1` branch** — the Rev-1 guides and the q2e-images skill do
not apply to `rev2`. `rev1` is the release line (no debugger); **`rev1-developer`** is the same
machine plus the hardware debugger, built as FPGA `q2e_developer` + firmware `...-developer`.

## Where the truth lives

This skill is the router and the workflow. The details belong to these files — read the relevant
one before answering, and cite it by section instead of paraphrasing from memory:

| Topic | Source of truth |
|---|---|
| Flashing, JTAG paths, JP1, load tools | `Documents/Guides/PROGRAMMING.md` (§1.1 = which image for which job) |
| Which FPGA image + ESP32 firmware pair for a job | the **q2e-images** skill (same table) |
| Machine profiles & modular slot backplane | `Machine/Profiles/*.json`, `Code/RTL/src/a2_slots.v`, `Tools/slot_profile.py` |
| Dynamic ROM staging | `Code/Firmware/src/a2_rom.c`, `Tools/flash_bundle.py` (dumps beside the bundle -> SPIFFS), PRD decision 58 |
| Machine firmware bundles & flashing | `Release/Bundles/`, `Tools/bundle.py`, `Tools/flash_bundle.py` |
| Apple II Mouse Interface Card | `Documents/PRD/11-fpga-mouse-card.md`, `Code/RTL/src/mouse_card.v` |
| Self-test interpretation | `Documents/Guides/SELFTEST.md` |
| Serial console commands | `Code/Firmware/README.md` §5 |
| REST API routes | `Code/Web/README.md` route table (implemented in `a2_api_routes[]`, `Code/Firmware/src/a2_api.c`) |
| Disk subsystem behaviour | `Code/Firmware/README.md` §2 |
| Boot sequence: reset sources, cold vs warm, slot scan, why boots fail | `Documents/Guides/BOOT_SEQUENCE.md` |
| Design intent | `Documents/PRD/00-index.md` (PRD 4.2 owns the FPGA/SOM design) |
| SPI protocol opcodes | `Code/Firmware/src/q2e_protocol.h` ↔ `Code/RTL/src/q2e_protocol.vh` |
| Release files and which are bench-proven | `Release/README.md` |
| CPU freeze (only if it ever returns) | `Documents/Guides/CPU_FREEZE_HANDOFF.md` (closed 2026-11-03) |

## The three build chains

Code lives in three places with separate toolchains, and a change in one often means rebuilding
another. The board lives on **COM49** at 115200 8N1 (check Device Manager if it moved).

| Area | Build | Deploy |
|---|---|---|
| FPGA — `Code/RTL` | `powershell -File Code/RTL/tools/build.ps1 [-Top q2e]` (also `-Top selftest`, `selftest_sig_gen`, `cpu_min`) → `Code/RTL/impl/pnr/<Top>.fs`. The script gates timing itself; don't trust a bare gw_sh exit code. | `python Tools/fpga_sram_load.py <file.fs> COM49` — SRAM, volatile test load; add `--flash` for permanent. JP1 on **1-2**. |
| MCU — `Code/Firmware` | `C:\Users\teren\.platformio\penv\Scripts\pio.exe run -e esp32-s3-wroom-1-n16r8` | same plus `-t upload --upload-port COM49` |
| Web — `Code/Web` | `npm run dev` while iterating (HMR, proxies `/api` to the device IP — no reflash needed) | `npm run export` regenerates `Code/Firmware/include/web_assets.h`, **then rebuild + reflash the MCU** — the UI ships inside the ESP32 flash image |

Chain gotchas, in order of how often they bite:

- **Web change not showing?** `npm run export` only writes the header; the change is live only
  after the firmware is rebuilt and flashed. This is the most-skipped step.
- **RTL build dies immediately on a fresh clone:** the Apple //e ROM dumps in `Code/RTL/roms/`
  (`apple2e_rom.hex` etc.) are Apple copyright and gitignored — `build.ps1` refuses to build
  without them. See `Code/RTL/roms/README.md` for the expected files.
- **SRAM vs flash:** a load without `--flash` is lost at power-off or ESP32 restart, and a fresh
  SRAM q2e image holds the CPU in reset until the firmware boot sequence releases it. To judge a
  q2e RTL change through a real boot, use `--flash`. A power cycle always returns the FPGA to the
  flash image — "it worked yesterday, blank today" often just means someone SRAM-loaded.
- **Image/firmware mismatch looks like a hardware fault** (e.g. selftest stuck at "Waiting for
  Copper"). Check the pairing with the q2e-images skill before blaming solder.
- Judge hardware with the `Release/` files that were proven on this board; a rebuilt selftest is
  not equivalent (`Release/README.md` explains which dates count).

## Driving and observing the board

- **Serial console** (COM49, 115200): `pio device monitor -p COM49 -b 115200`, or
  `powershell -File Tools/serial_monitor.ps1` for a timestamped headless log.
  Commands in Firmware README §5: `status`, `mode`, `disks`, `mount`, `boot totalreplay|dos33|prodos`,
  `type <string>`, `capture`, `mem`, `video`, `wifi_connect`… An unrecognized line is ignored with a warning; only `type <string>` types into
  the //e (followed by Return).
- **One COM port, one owner.** Close `pio device monitor` before running any transfer tool
  (`fpga_sram_load.py`, `upload_disk_file.py`, `board_smoke.py`, `test_api.py`) — they all need the
  port, and a held port looks like a dead board.
- **REST API:** every route behaves identically over HTTP (port 80) and over USB via the console's
  `api <id> <METHOD> <path> [body]` framing. Screenshots: `GET /api/screen/capture` or `capture`.
  `Tools/test_api.py <COM> <ip>` proves the two links agree.
- **Disks:** mount/unmount and boot presets persist in `A2CONFIG.TXT`. PC↔card file moves use
  `Tools/upload_disk_file.py` / `download_disk_file.py` (CRC-checked packets;
  `q2e_transfer.py` is the engine). A disk that is mounted in a drive cannot be replaced — eject it
  first.
- **On every //e boot test, read the disk lines in the ESP32 log**, not just the screen. The boot
  log should include `JTAG IDCODE 0x0000081B: GW2A-18 found` (PROGRAMMING.md §5.3 has the table of
  bad readings and their causes).

## Verify before claiming done

1. Touched pins, partitions, or the SPI protocol? `python Tools/check_ssot.py` — it cross-checks
   the mirrors (`q2e_protocol.h` ↔ `.vh`, `pins.csv` ↔ PRD, partitions) and gates commits.
2. Hardware repo too? `python Tools/check_all.py` adds KiCad ERC/DRC/production checks (needs
   KiCad's bundled Python; `KICAD_PY` env overrides).
3. After **any** flash, run the smoke test before declaring success:
   `C:\Users\teren\.platformio\penv\Scripts\python.exe Tools/board_smoke.py COM49
   [--expect-screen TEXT] [--expect-drives s6d1,...] [--expect-track 2]` (needs pyserial, hence the
   PIO Python; it checks status, screen text, mounted drives and that the boot disk actually
   loaded, over the same API path the Web UI uses, and exits
   non-zero on failure so it can gate a release).
4. Reset contract: `Tools/reset_matrix.py COM49 <ip>` proves cold and warm resets for BASIC,
   DOS 3.3, ProDOS and MECC, and that Ctrl-Reset actually asserted RESB
   (`Documents/Guides/BOOT_SEQUENCE.md` §7).
5. Other bench tools: `test_api.py` (USB vs HTTP parity), `test_transfer.py` (file transfers),
   `test_wifi.py`, `test_screencap.py`.

## Physical facts that bite

- **JP1 silkscreen is swapped on every Rev 1 board**: shunt on **1-2** selects the ESP32 JTAG path
  (what `fpga_sram_load.py` needs); 2-3 selects the Gowin cable on J5. Ignore the printed labels —
  PROGRAMMING.md §2 has the real table and how to find pad 1.
- The Gowin cable on J5 currently finds no device on the Rev 1 bench (PROGRAMMING.md §8.2) — use
  the ESP32 path for everything.
- "The board is dead" is usually one of: port held by another process, SRAM-only image lost at
  power-cycle, image/firmware mismatch, or a disk `A2CONFIG.TXT` names that fails to mount. Work
  the cheap checks before touching hardware.
