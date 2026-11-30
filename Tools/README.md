# Tools

Repository-wide scripts for machine profiles, bundling, flashing, SSOT verification, and hardware-in-the-loop bench testing.

> **Note:** Scripts that interact with the board over USB serial (`pyserial`) can be run with PlatformIO's Python (`%USERPROFILE%\.platformio\penv\Scripts\python.exe`) or any Python with `pyserial` installed. Domain-specific build/generation scripts live in `Code/RTL/tools/`, `Code/Firmware/tools/`, and `Code/Web/scripts/`. End users on Windows can use the standalone zero-Python launcher at `Release/Q2e-Flasher.bat`.

## 1. Profiles, Bundling & Release
| Script | Purpose |
| :--- | :--- |
| `slot_profile.py` | Profile Builder & SSOT manager: `help`, `info [name]`, `list`, `show`, `validate [--all]`, `check-roms`, `toolchains`, `create`, `modify`, `delete`, `build <name\|--all> [--skip-rtl]`, `flash <name> [--build] [--port COMx\|--host IP]`. Factory presets (`core`, `cpm`, `diagnostic`, `gaming`, `gui`, `pcpi`) are read-only; hardware edits require Gowin EDA / PlatformIO |
| `apply_profile.py` | Apply a slot profile to RTL (`q2e_cards_cfg.vh`, `build_q2e.tcl`, `q2e.sdc`) and Firmware (`q2e_cards_cfg.h`); skips unchanged writes |
| `bundle.py` / `bundle.ps1` | Package a profile into `Release/Bundles/q2e_bundle_<profile>.zip` (factory) or `build/Bundles/q2e_bundle_<profile>.zip` (custom) and auto-update `Release/manifest.json`; `bundle.ps1` delegates to `slot_profile.py build` |
| `update_all_profiles.ps1` | Rebuild all 6 factory profiles with `Q2E_PUBLIC_RELEASE=1` (`--skip-rtl` by default; pass `-FullRtl` for full FPGA synthesis) |
| `build_selftest_all.ps1` | Prebuild all 5 self-test FPGA bitstreams (`selftest`, `selftest_cpu_sig_gen`, `selftest_sig_gen`, `cpu_min`, `sram_test`) and merged ESP32 self-test firmware (`Q2E_PUBLIC_RELEASE=1`) into `Release/SelfTest/` |
| `flash_bundle.py` | Unified one-step bundle flasher over USB-C (`--port`) or Wi-Fi HTTP OTA (`--host`, `--token`); resets machine settings & drives to profile defaults on flash only and triggers the 5s HDMI `FLASHING COMPLETE` notice |
| `build_flash_bundle_exe.ps1` | Package `Tools/flash_bundle.py` into the standalone zero-Python `Release/flash_bundle.exe` (PyInstaller in an isolated build venv) and update `Release/manifest.json` |
| `gen_release_manifest.py` | Generate or `--verify` `Release/manifest.json` (CRC32 & SHA-256 for all release bundles and `flash_bundle.exe`) |
| `profile_builder_server.py` | Local PC HTTP + SSE bridge (`127.0.0.1:8765`) for the Web UI Profile Manager & Build Progress Modal |

## 2. USB / Serial Board Utilities
| Script | Purpose |
| :--- | :--- |
| `fpga_sram_load.py` | Load a Gowin `.fs` bitstream into FPGA SRAM (or `--flash` to SOM SPI flash) via Copper |
| `q2e_transfer.py` | CRC-checked 4 KB packet file transfer engine over USB serial |
| `upload_disk_file.py` | Upload a local disk image or file to `/sdcard/` (or `/spiffs/`) on the board |
| `download_disk_file.py` | Download a file from the board's SD card over USB serial |
| `send_cmd.py` | Send a single serial console command to the board (`python Tools/send_cmd.py <cmd> [COMx]`) |
| `serial_monitor.ps1` | Headless timestamped serial console monitor |

## 3. Verification & Bench Tests
| Script | Purpose |
| :--- | :--- |
| `check_ssot.py` | Cross-check all 16 SSOT mirrors (pins, partitions, SPI protocol, CSTs, ROMs, cards, profiles, and self-test) |
| `test_slot_profile_create.py` | Unit tests for `slot_profile.py` (read-only presets, required ROM checks, toolchain save-gating) |
| `board_smoke.py` | Bench smoke test (status, screen text, mounted drives, head track, BASIC commands) |
| `disk_smoke.py` | Full Disk II + ProDOS HD + Floating Bus (`Fidelity.woz`) bench smoke test |
| `disk_titles.py` | Boot a list of slot-6 images and capture screens/text for review |
| `reset_matrix.py` | Cold/warm reset matrix across BASIC, DOS 3.3, ProDOS, and MECC |
| `rom_matrix.py` | End-to-end ROM set matrix (`enhanced`, `original`, UK/DE variants) |
| `speak_test.py` | Mockingboard SSI-263 speech bench test |
| `test_all_profiles.py` | Master verification suite across all profiles (`validate`, `fw`, `rtl`, `bundle`, `hardware`) |
| `test_api.py` | Verify REST API parity between USB serial and HTTP |
| `test_screencap.py` | Verify ESP32 screen capture pixels against an independent render |
| `test_transfer.py` | Stress-test USB file transfers against packet loss/corruption |
| `test_wifi.py` | Test Wi-Fi connect/disconnect/reconnect and NVS persistence |
| `run_all_graphics_tests.py` | Run graphics mode captures over USB serial (`python Tools/run_all_graphics_tests.py [COMx]`) |

## 4. Disk Image Generators
| Script | Purpose |
| :--- | :--- |
| `gen_fidelity_disk.py` | Generate `Machine/Disks/Fidelity.dsk` floating-bus board gate |
| `gen_fidelity_woz.mjs` | Convert `Fidelity.dsk` to `Machine/Disks/Fidelity.woz` for slot 6 |
