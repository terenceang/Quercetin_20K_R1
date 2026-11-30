# Tools

Repository-wide scripts for machine profiles, bundling, flashing, SSOT verification, and hardware-in-the-loop bench testing.

> **Note:** Scripts that interact with the board over USB serial (`pyserial`) should be run with the PlatformIO Python (`C:\Users\teren\.platformio\penv\Scripts\python.exe`). Domain-specific build/generation scripts live in `Code/RTL/tools/`, `Code/Firmware/tools/`, and `Code/Web/scripts/`.

## 1. Profiles, Bundling & Flashing
| Script | Purpose |
| :--- | :--- |
| `slot_profile.py` | Profile Builder & SSOT manager: `help`, `info [name]`, `list`, `show`, `validate [--all]`, `check-roms`, `toolchains`, `create`, `modify`, `delete`, `build <name\|--all> [--skip-rtl]`, `flash <name> [--build] [--port COMx\|--host IP]`. Factory presets (`core`, `cpm`, `diagnostic`, `gaming`, `gui`) are read-only; hardware edits require Gowin EDA / PlatformIO |
| `apply_profile.py` | Apply a slot profile to RTL (`q2e_cards_cfg.vh`, `build_q2e.tcl`, `q2e.sdc`) and Firmware (`q2e_cards_cfg.h`); skips unchanged writes |
| `bundle.py` / `bundle.ps1` | Package a profile into `Release/Bundles/q2e_bundle_<profile>.zip` (factory) or `build/Bundles/q2e_bundle_<profile>.zip` (custom); `bundle.ps1` delegates to `slot_profile.py build` |
| `build_selftest_all.ps1` | Prebuild all 5 self-test FPGA bitstreams (`selftest`, `selftest_cpu_sig_gen`, `selftest_sig_gen`, `cpu_min`, `sram_test`) and merged ESP32 self-test firmware into `Release/SelfTest/` |
| `flash_bundle.py` / `flash_bundle.ps1` | Unified one-step bundle flasher over USB-C (`--port`) or Wi-Fi HTTP OTA (`--host`, `--token`); resets machine settings & drives to profile defaults on flash only and triggers the 5s HDMI `FLASHING COMPLETE` notice |
| `profile_builder_server.py` | Local PC HTTP + SSE bridge (`127.0.0.1:8765`) for the Web UI Profile Manager & Build Progress Modal |
| `update_all_profiles.ps1` | Thin wrapper around `slot_profile.py build --all --skip-rtl` (pass `-FullRtl` for full FPGA rebuild) |

## 2. USB / Serial Board Utilities
| Script | Purpose |
| :--- | :--- |
| `fpga_sram_load.py` | Load a Gowin `.fs` bitstream into FPGA SRAM (or `--flash` to SOM SPI flash) via Copper |
| `q2e_transfer.py` | CRC-checked 4 KB packet file transfer engine over USB serial |
| `upload_disk_file.py` | Upload a local disk image or file to `/sdcard/` (or `/spiffs/`) on the board |
| `download_disk_file.py` | Download a file from the board's SD card over USB serial |
| `send_cmd.py` | Send a single serial console command to the board |
| `serial_monitor.ps1` | Headless timestamped serial console monitor |

## 3. Verification & Bench Tests
| Script | Purpose |
| :--- | :--- |
| `check_ssot.py` | Cross-check all 16 SSOT mirrors (pins, partitions, SPI protocol, CSTs, ROMs, cards, profiles, and self-test) |
| `test_slot_profile_create.py` | Unit tests for `slot_profile.py` (read-only presets, required ROM checks, toolchain save-gating) |
| `board_smoke.py` | Bench smoke test (status, screen text, mounted drives, head track, BASIC commands) |
| `selftest_menu.py` | Interactive board bring-up & self-test menu (captures `Y_OSC1 14M`/PLL/SRAM/CPU logs, flashes `Release/SelfTest/`, SRAM-loads `selftest_cpu_sig_gen` / `selftest_sig_gen` with hardware safety prompts, restores Apple //e bundles) |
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
| `run_all_graphics_tests.py` | Run graphics mode captures over COM49 |

## 4. Disk Image Generators
| Script | Purpose |
| :--- | :--- |
| `gen_fidelity_disk.py` | Generate `Machine/Disks/Fidelity.dsk` floating-bus board gate |
| `gen_fidelity_woz.mjs` | Convert `Fidelity.dsk` to `Machine/Disks/Fidelity.woz` for slot 6 |
