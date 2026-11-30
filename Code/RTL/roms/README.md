# ROM images (generated)

The `.hex` files in this folder are **build artifacts**. Do not edit or
supply them by hand: `Code/RTL/tools/build.ps1` runs
`Code/RTL/tools/gen_roms.py` before every build, which converts your
binary dumps from `Machine/ROMs/` into these files and validates them
against the SSOT, `Code/RTL/tools/roms.csv` (line count and the CRC32 of
the known-good ROM). A missing, wrong-size or wrong-variant dump fails
the build before synthesis, so a blank or wrong ROM cannot reach the
FPGA silently.

To build: drop your dumps under `Machine/ROMs/` (see that folder's README
for the exact filenames and its `System/Enhanced/`, `System/Original/`,
`Keyboard/`, `Cards/` and `Diagnostic/` subfolders) and run `build.ps1`.
`build.ps1 -RomSet <set>` selects the ROM set (`enhanced` is the default;
see `Machine/ROMs/README.md` for the six sets: the two system-ROM versions
and each with US/UK/German video ROM). That is the only place
user ROMs ever go — nothing here is supplied or edited by hand, including
`disk2_p5a.hex` (Disk II boot ROM 341-0027), which is generated from its
dump like everything else.

Only the simulator reads these hex files (`$readmemh` under `Q2E_SIM_ROMS`,
which `sim/run_sim.py` defines). The bitstream carries no ROMs: on the board
Copper stages them over SPI at every boot from SPIFFS, where
`Tools/flash_bundle.py` put the user's own dumps (PRD decision 58). Copper's
screen capture renders with that same character ROM; the splash text is the
public-domain font8x8.
