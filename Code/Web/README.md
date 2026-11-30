# Web UI & Settings for Project Quercetin //e 20K (Q2e)

A high-performance, single-page companion application served directly from the **ESP32-S3 (Copper)** microcontroller's flash memory.

---

## Overview

The Web UI connects to Copper's embedded HTTP server (`a2_web_input.c`) over Wi-Fi, or over USB through the serial console's `api` framing - every route behaves the same on both links. It is one page with these panes:

- **Disks & Storage** (`DiskPane`): Slot 6 Drive 1/2 and Slot 7 Unit 1/2 mount/eject with sizes and block counts, plus the MicroSD library in `/sdcard/Disks` (`.woz`, `.dsk`, `.do`, `.po`, `.nib`, `.hdv`, `.2mg`) with search, sort, upload, delete, download, **`+ New blank`** (140 KB `.woz` floppy), and **`+ New HD`** (ProDOS-formatted `.hdv`, 800 KB–32 MB, when Slot 7 is present). A WOZ can be downloaded decoded to a `.dsk`. `src/woz.js` builds `.dsk`/`.po` conversions and new blank WOZ2 disks with **51,024-bit tracks** (`TRACK_BITS`, 300 RPM at the //e's 4-CPU-cycle bit cell; 50,000-bit tracks spin at ~306 RPM and wrap on full-track formats). Only the cards the FPGA image has are shown: `/api/profile`'s `card_mask` (`src/cards.js`) hides a slot's drives, its boot presets and, with no SSC, the Modem pane.
- **One-click boot presets**: Total Replay (Slot 7 HD), DOS 3.3 and ProDOS 2.4.2 (Slot 6 floppy), each `POST /api/disks/boot`.
- **Screen** (`Screen`): captures from the board's one engine (`a2_screencap.c`) - NTSC render, then PNG (BMP when smaller) - with the active mode name taken from `/api/screen`, copy-as-text, optional auto-refresh, and Pointer Lock mouse capture (`0xFF 0x05`) when the Apple II Mouse Card is present.
- **Keyboard** (`Keyboard`): the //e key map, modifier handling, a direct browser-keystroke mode, the reset keys, and a turbo-colored `POWER` indicator (green 1.023 MHz, orange 3.58 MHz, red 7.16 MHz). The string-entry box and quick keys described lower down are on the `/retro` page, not here.
- **Console** (`Console`): the USB console's output and command line, over `/api/live`.
- **Debugger** (`DebuggerPane`): present in the **developer image** (`rev1-developer`, FPGA `q2e_developer`). The release `rev1` image has no hardware debugger for the pane to drive and ships without it.
- **Config** (`ConfigPane`): a popup, opened from the **⚙ Config dropdown** in the top bar - pick a section (Presets & Boot, Boot Splash, HDMI Video, Wi-Fi & Network, Time & RTC/NTP, Bluetooth/Gamepad, USB Host, Web API Token) and the popup shows just that section; close it and pick the dropdown again to reach another. The dropdown's last item, **⛔ Cold Boot**, restarts the machine (hardware reload and autoboot) after a confirmation. Features live Wi-Fi join/scan/disconnect, immediate QR code display for network onboarding, DS3231 RTC and NTP time synchronization, USB host port 5 V power, boot splash management, HDMI video mode and scanlines, controller mapping, Web API authentication token management, and board telemetry.
- **Paddles** (`Gamepad`): Open/Solid-Apple pushbuttons, 2D virtual stick and sliders, HTML5 Gamepad API bridge (polled once in `App.tsx`), and live Port 2 USB Host gamepad mirror.
- **Printer** (`PrinterPane`): captured Grappler+ Centronics parallel printer output (plain text, ESC/P dot-matrix render, PDF export, clear).
- **Modem** (`ModemPane`), and a firmware flash progress bar (`FlashBar`).

---

## Tech Stack

- **Framework**: React 19 + TypeScript
- **Bundler**: Vite with `vite-plugin-singlefile`
- **Embedded Asset Packaging**: `scripts/export_to_mcu.py` gzips the single-file bundle (~758 KB down to ~236 KB) and generates `Code/Firmware/include/web_assets.h`. That header records the exact original and gzipped sizes it was built with — quote those, not this line. Copper serves the asset from flash with `Content-Encoding: gzip`.

---

## REST API Reference (Port 80)

Every `/api/` route below works identically over HTTP and USB (`Code/Firmware/src/a2_api.c`; frames described in `api.js`), except those marked HTTP only. `Tools/test_api.py` compares them. Cross-origin requests from third-party sites are refused with `403`; optional token authentication (`X-A2-Token` / `?token=`) can be enabled via `/api/auth` or the console `auth on` command.

| Endpoint | Method | Payload / Response | Description |
| :--- | :--- | :--- | :--- |
| `/` | `GET` | HTML (`Content-Encoding: gzip`) | Serves the React 19 single-page application. |
| `/retro` | `GET` | Text/HTML | Lightweight retro monospace HTML console fallback. |
| `/api/profile` | `GET` | JSON (`{profile, description, card_mask, motherboard, slots}`) | Active machine profile, motherboard invariants (RamWorks III 1MB, No-Slot Clock, staged ROM), and slot 1–7 card assignments. |
| `/api/status` | `GET` | JSON (`{resb, phi2, kbd_strobe, akd, last_key, video_mode, pll, ramworks, fw, proto, image, job}`) | Telemetry from the 65C02 and FPGA, firmware version, and last async `?async=1` job status. |
| `/api/screen` | `GET` | JSON (`{mode_name, width, height, page, ...}`) | Active Apple //e video mode and VRAM geometry. |
| `/api/screen/capture?dest=` | `GET` | `stream` (default): the image (`image/png`, or `image/bmp`). `sd`: JSON `{path, partial}`. `stream,sd`: both. | The one capture path. `X-Capture-Partial: 1` means aux RAM failed to read, so 80-column and double-res modes show their main half. Double hi-res takes about 2 s, as aux RAM comes through the display's line buffer. Only `sd` writes to the card. Over USB the same bytes come from the console's `capture usb`. |
| `/api/screen/text` | `GET` | `text/plain` | The text page as 24 rows of 40 or 80 columns. |
| `/api/live` | WebSocket, HTTP only | The USB console's bytes, both ways | Keys, paddles, reset and command lines in; logs and replies out, plus a status line every second. Raw file and FPGA transfers stay on USB. |
| `/api/disks` | `GET` | JSON (`{s6d1, s6d2, s7d1, s7d2, head, config_ok, save_failed}`) | Mount status, size/blocks, a `failed` flag per drive (a file `A2CONFIG.TXT` names that would not mount), whether the config file could be read, and `save_failed` for S6D1 and S6D2 (the last save failed and is being retried; mount and unmount answer 409 if it never succeeds). |
| `/api/disks/library`| `GET` | JSON (`[{name, size}, ...]`) | The disk images in `/sdcard/Disks`. |
| `/api/disks/file?name=&offset=&len=` | `GET` | The bytes, up to 32768 at a time | A piece of a disk image. Fewer than `len` bytes means the end of the file. |
| `/api/disks/file?name=` | `DELETE` | JSON | Removes the image. 409 if it's in a drive. |
| `/api/disks/upload?name=` | `POST` | The file as the body | HTTP only: over USB the page uses `FILE_WRITE`, and `FILE_READ` to download (`transfer.js`). A failed upload leaves any old copy alone. 409 if that disk is in a drive. |
| `/api/disks/mount` | `POST` | `{"slot": 6\|7, "drive": 1\|2, "path": "...", "ro"?: boolean}` | Mounts a disk image to the specified slot and drive (optional `ro: true` mounts read-only). |
| `/api/disks/unmount`| `POST` | `{"slot": 6\|7, "drive": 1\|2}` | Ejects disk from the specified slot and drive. |
| `/api/disks/boot` | `POST` | `{"preset": "dos33" \| "prodos" \| "totalreplay"}` | 1-click mounting and booting of preset operating systems. |
| `/api/boot` | `GET` | JSON (`{splash, boots_from, s6d1, s6d2, s7d1, s7d2}`) | What the next boot does. `boots_from` is `s7d1`, `s6d1` or `prompt`. No control on the dashboard yet. |
| `/api/boot` | `POST` | `{"splash": true\|false, "restart": true}` | Either key may be left out. `splash` is saved in `A2CONFIG.TXT`; `restart` boots now. |
| `/api/input` | `POST` | `{"key": 0..127, "buttons": b}`, `{"keys_up": true}`, `{"reset": 1\|0, "buttons": b}`, `{"pdl0": 0..255, "pdl1": 0..255, "buttons": b}`, `{"mouse": true, "dx": -127..127, "dy": -127..127, "buttons": b}`, `{"text": "..."}` | Keys (press and release are separate), reset, paddles, mouse movement/buttons, typed text. `text` is queued with strobe-aware pacing (10–60 ms/char); mouse and gamepad updates never block on `text`. PB0–PB2 are merged across USB, Web, and API sources. |
| `/api/wifi` | `GET` | JSON (`{connected, state, ssid, saved, error, ip, rssi, ap_ssid, ap_ip}`) | `state` is `connected`, `connecting` or `off`. `saved` is the network it goes back to; `error` says why a new one failed. Passwords never come back. |
| `/api/wifi` | `POST` | `{"ssid": "...", "password": "..."}` | Tries the network. Saved once it gives an address; after 3 failures the board returns to the saved one. |
| `/api/wifi/scan` | `GET` | JSON (`[{ssid, rssi, auth}, ...]`) | Networks in range. Takes a few seconds. |
| `/api/wifi/disconnect` | `POST` | none | Leaves the network until `/api/wifi/reconnect` or a restart. |
| `/api/wifi/reconnect` | `POST` | none | Joins the saved network. |
| `/api/config` | `GET` | JSON (`{chip, version, splash, video, scanlines, hdmi_video, hdmi_scanlines, drive_sound, analog_audio, hdmi_audio, audio_present, speed, speed_known, slow_disk, speed_present, speed_echo, slow_disk_echo, http_ota, free_heap, psram_size, ip, tz, auth_required, token}`) | The board. `video`/`scanlines`/`speed`/`slow_disk` are the wanted settings; `hdmi_video`/`hdmi_scanlines`/`speed_echo`/`slow_disk_echo` are what the FPGA echoes (`speed_present: false`, once `speed_known` is true, when the bitstream has no 0x49 register; `hdmi_video: "absent"` when it has no 0x43). `speed` is `0` 1.023 MHz, `1` 3.58 MHz, `2` 7.16 MHz. |
| `/api/config` | `POST` | `{"video": "off\|color_tv\|green\|amber\|white", "scanlines": 0\|25\|50\|75, "speed": 0\|1\|2, "slow_disk": true\|false, "splash": true\|false, "drive_sound": true\|false, "analog_audio": true\|false, "hdmi_audio": true\|false, "auth_required": true\|false, "token": "XXXX"}` | Any key may be left out. `video`/`scanlines`/`audio`/`speed`/`slow_disk`/`auth`/`token` are saved in NVS; `splash` in `A2CONFIG.TXT`. A bad `speed` is `400`. |
| `/api/auth` | `GET` | JSON (`{auth_required, token}`) | Whether HTTP requests must present `X-A2-Token` (optional by default) and current 4-character token. |
| `/api/auth` | `POST` | `{"enabled": true\|false, "token": "XXXX", "rotate": true\|false}` | Toggles token requirement, updates custom 4-character token, or rotates a fresh random token. |
| `/api/splash` | `GET` | JSON (`{enabled, source, bytes, max, stored}`) | The boot-splash artwork: `source` is `custom` (`/spiffs/splash.hgr`) or `builtin` (compiled in). `max` is 6400. |
| `/api/splash` | `POST` | The artwork as the body (exactly 6400 bytes) | HTTP only. 160 rows of 40 hi-res bytes in y order; stored in SPIFFS, shown on the next boot as the hi-res splash. With no custom artwork the built-in 720 x 480 splash is shown instead (PRD decision 45); it cannot be uploaded yet. |
| `/api/splash` | `DELETE` | none | Deletes the custom artwork; the built-in one is used again. |
| `/api/splash/data` | `GET` | `application/octet-stream`, 6400 bytes | The artwork in use, for the preview and for export. Works on both links. |
| `/api/ssc` | `GET` | JSON (`{card:{present, tx, attn}, online, connected, peer, baud, dtr, dcd, dsr, echo, verbose, status, cmd, ctrl, pending, to_card, from_card}`) | The slot 1 Super Serial Card and the virtual modem. `status`/`cmd`/`ctrl` are the live 6551 registers; `to_card`/`from_card` are ring depths. |
| `/api/ssc` | `POST` | `{"action": "dial", "host": "...", "port": 23}`, `{"action": "hangup"}`, `{"action": "at", "command": "ATZ"}` | Starts a session or types an AT line at the modem. The modem's answers (`OK`, `CONNECT 9600`, `NO CARRIER`) appear **on the //e**, where an AT terminal expects them. |
| `/api/printer` | `GET` | JSON (`{bytes, text}`) or `text/plain` with `?raw=1` | Captured Grappler+ Centronics parallel printer buffer (up to 64 KB). |
| `/api/printer/clear` | `POST` | none | Clears the captured printer buffer. |
| `/api/rtc` | `GET` | JSON (`{status, datetime, temp_c, osf, ntp_synced}`) | The DS3231. |
| `/api/rtc` | `POST` | `{"epoch": ms, "tz": 8}` or `{"sync_ntp": true, "server": "...", "tz": 8}` | Sets the clock. |
| `/api/ntp` | `GET` | JSON (`{status, synced, server, epoch}`) | NTP state. |
| `/api/ntp` | `POST` | `{"server": "...", "tz": 8}` | Syncs now and programs the RTC. |
| `/api/host` | `GET` | JSON (`{status, power, fault, port, initialized, keyboards, mice, gamepads, pdl0, pdl1, buttons}`) | Port 2 USB Host power, overcurrent fault, and connected HID/X-Input counts & paddle state. |
| `/api/host` | `POST` | `{"power": true\|false}` | Switches it. |
| `/api/system/reset` | `POST` | `{"action": "warm" \| "cold" \| "esp_restart"}` | Pulses warm reset (default), runs cold reset handshake, or restarts the ESP32 after answering. |
| `/api/system/debug` | `GET`/`POST` | JSON (`{status, level, level_num}`) | Read, or set with `{"level": "debug" \| 0-5}`, the firmware log level. Same as the console's `debug`. |
| `/api/update/rom?name=&profile=` | `POST` | Raw ROM bytes (up to 64 KB) | HTTP only. Stages a ROM into `/spiffs/roms/<name>`. |
| `/api/update/fpga?sram=0\|1&sum=&crc=&profile=` | `POST` | Raw FPGA bitstream (up to 4 MB) | HTTP only. Programs FPGA SRAM or flash over JTAG. |
| `/api/update/ota?profile=` | `POST` | Raw firmware binary (64 KB–4 MB) | HTTP only. Streams firmware into inactive OTA partition and reboots. |

---

## Development Workflow

From the `Code/Web` directory:

```bash
# 1. Install dependencies
npm install

# 2. Run local development server with Hot Module Replacement (HMR)
# (Proxies /api/* to the ESP32 IP defined in vite.config.ts)
npm run dev

# 3. Build single-file production asset:
npm run build

# 4. Build and export directly to Code/Firmware/include/web_assets.h:
npm run export
```
