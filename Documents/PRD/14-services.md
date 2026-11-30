# 14. Storage, Serial, Web, Status, Capture, Security

> Part of the Q2e PRD, see [index](00-index.md).

## 14.1 Storage Engine, Disk Library & Mount Persistence (`mounts.json`)

- **The SD card is the library.** Disk images live in `/disks` (floppies) and `/hd` (ProDOS volumes), in any subfolders. The web UI (FR5.3) and the serial console both browse it; copying files in from a PC is the primary way to add disks.
- **Mounts persist.** Copper writes the current mounts (drive 1, drive 2, slot 7 volumes, and each image's write-protect flag) to `/config/mounts.json` on the SD card whenever they change. The file is small and written atomically (write a temporary file, then rename).
- **Warm reset:** the Apple's reset key or a menu reset does not touch Copper, so the mounts and the DDR3 images stay exactly as they were.
- **Cold boot (power cycle):** after the ROM is loaded (2.2.3.5, step 7), Copper reads `mounts.json`, re-mounts each image and pushes it to DDR3 (about 0.2 s per floppy) before releasing the CPU reset, so the disks are there when the Apple boots. Slot 7 volumes are mounted before the CPU starts too.
- **Missing or changed file:** if an image listed in `mounts.json` is gone, that drive stays empty and the web UI and console show a warning ("D1: GAME1.DSK not found"); the other mounts are unaffected. No SD card means no mounts (message 5).
- **Unsaved writes:** dirty tracks are flushed to the SD card as in FR3.1, so after a cold boot the image on the card already holds everything the Apple wrote.
- **Why the SD card and not ESP32 flash:** the setting travels with the card, so moving the card to another board brings the same disks, and flash wear is avoided.


---

## 14.2 Serial Communications, Virtual Modem & Networking (Super Serial Card ACIA 6551 & Telnet)

> **Implementation status (2026-11-14):** FR4.1 and FR4.2 are implemented: `src/ssc.v` (slot 1 or 2 by profile; slot 2 in `default`) with the 341-0065 card ROM staged by Copper, the datasheet 6551 decode (decision 39), and `src/ssc_modem.c`; `sim/tb_ssc.v` covers the card. The modem path is bench-verified; `PR#n`/`IN#n` through the card ROM and interrupt-driven receive are **not yet bench-tested**. Incoming calls, XMODEM/ZMODEM and TLS/SSH are out of scope (§18.6).

- **FR4.1 SSC Emulation**: a 6551 ACIA in **slot 1 or 2** (a profile choice; slot 2 in `default`) — the ACIA sits at +$8 of the slot's 16 bytes, as on the real card, so `$C098-$C09B` in slot 1 and `$C0A8-$C0AB` in slot 2 (addresses below are for slot 1) — bridged to Copper over the SPI link (opcodes `0x60`-`0x62`, §12.2). The FPGA carries bytes and the modem lines only:
  - `$C091`/`$C092` read the two DIP switch blocks (default `$E1`/`$00`: 9600 baud, SIC/P8 mode, 8N1), which is where the card ROM takes its baud and mode.
  - The card ROM (341-0065, user-supplied) answers `$C100` from ROM offset `$700` and the full 2 KB at `$C800-$CFFF`, claimed by a `$C1xx` access and released by `$CFFF`, as a real card's `$C800` window is. Copper stages the ROM at boot (decision 58).
  - `0x60` Copper → Silicon: up to 28 bytes into the card's 256-byte receive FIFO.
  - `0x61` Silicon → Copper: readback window `{count, status, command, control, data}`; the card moves up to 28 transmit bytes into the window and pops them.
  - `0x62` Copper → Silicon: DCD/DSR. DTR and the baud code come back in `0x61`.
  - Telemetry byte 13, bits 2-0: card present, transmit data waiting, and attention (command/control written since the last `0x61`).
  - The decode follows the datasheets (`Documents/Datasheets/`, decision 39): status bit 7 IRQ, bits 6/5 DSR/DCD **active low**, bit 4 TDRE, bit 3 RDRF, bit 2 overrun (cleared by a status read), bits 1/0 framing/parity (always clear on a byte pipe — a recorded deviation). The receive interrupt is raised per byte: on a byte arriving in an empty FIFO and on a data read that leaves bytes waiting. Command: bit 0 DTR, which also enables the receiver; bit 1 receiver/line-IRQ disable; bits 3:2 transmitter control (01 = transmitter interrupt on, as on the original card's NMOS 6551; otherwise RTS/break). The transmitter interrupt is raised when the data register empties: after each byte written, and at once when it is enabled with the register empty; bit 4 echo; bits 5-7 parity. Control: bits 3:0 baud (0 = 16× external, 1-15 = 50/75/109.92/134.58/150/300/600/1200/1800/2400/3600/4800/7200/9600/19200), bit 4 receiver clock, bits 5-7 word length/stop bits. A programmed reset clears overrun and command bits 4:0 (so DTR drops) and keeps control and the FIFOs.
- **FR4.2 Virtual Modem**: the Hayes-compatible `AT` interpreter and telnet client run on Copper (`src/ssc_modem.c`), so they work with Wi-Fi on and no PC attached. It implements `AT`, `A/`, `ATE`, `ATV`, `ATQ`, `ATZ`, `ATH`, `ATO`, `ATI`, `ATDT host[:port]`, `ATDT LOOP`, `ATDT ws://…` (refused: no WebSocket client), the `AT&C`/`AT&D`/`AT&F` lines, and `ATS n=v` / `ATS n?` (defaults `S2=43`, `S12=50`). Results are words (`CONNECT 9600`) or digits with `V0`. Data mode forwards bytes to the socket, answers telnet option negotiation (accepts ECHO/SGA, refuses the rest), strips subnegotiation, doubles an outgoing `0xFF`, and leaves data mode on the `+++` guard. DTR dropping hangs up (`&D2`). A dial runs in its own task, so the modem stays live while it resolves and connects; a key or a DTR drop abandons it with `NO CARRIER`, and a new `ATD` answers `BUSY` until the abandoned attempt has unwound (10 s at most). Bytes reach the card at the baud rate the control register names, so the Apple's polling software keeps its timing; when the Apple falls behind, bytes wait in the socket rather than being dropped. Responses appear **on the //e**, where an AT terminal expects them; the console and REST API only start and inspect the session. `ATS0=1` is accepted but there is no listener: incoming calls are out of scope.
- **FR4.3 Network Clock & Hardware RTC**:
  - **SNTP Network Clock**: When Wi-Fi is connected, SNTP client on Copper synchronizes UTC time from NTP servers and updates local system time.
  - **Hardware I2C RTC**: Supports the onboard battery-backed I2C RTC chip (**Maxim/ADI DS3231** TCXO at `0x68`) soldered on the mainboard (`U_RTC`) with an off-board CR2032 battery on the PicoBlade 1.25 mm connector `J_RTC_BAT`, connected to ESP32 I2C pins (GPIO 1/2, §3.3). Provides instant, accurate date/time on cold boot with >15 year battery life even in 100% offline environments (no Wi-Fi). When Wi-Fi is active, SNTP periodically disciplines the DS3231.
  - **No-Slot Clock Bridge**: Copper synchronizes the FPGA-emulated Dallas DS1216/DS1315 No-Slot Clock (§8) living transparently in ROM space via SPI opcode `0x25` (`OP_RTC_SYNC`). This automatically yields accurate date/time stamping for ProDOS 8 / ProDOS 16 / GS/OS files without dedicating any expansion slot.


---

## 14.3 Embedded Web Management Portal & REST API (React 19 + TypeScript + Vite)
> **Note on Web UI:** The Web UI is the primary settings and diagnostics interface, and the serial console carries the same operations for headless use. All machine settings, drive mounting, network configuration, and diagnostics are reached there; nothing is drawn over the HDMI picture. Wi-Fi and the web UI can be disabled entirely in settings, leaving the serial console.

- **FR5.1 Responsive UI**: React 19 + TypeScript single-page application bundled into a single self-contained gzipped asset in `Code/Firmware/include/web_assets.h`.
- **FR5.2 Drive Management**: Real-time display of Drive 1 and Drive 2 mount status, read-only/read-write switches, track counter, and eject controls.
- **FR5.3 Disk Library**: Browse the SD card library (`/disks/` and `/hd/`, FR3.5), mount directly into drives, and upload new images (`.dsk`, `.po`, `.nib`, `.2mg`) through multipart HTTP POST.
- **FR5.4 Hardware Settings (implemented):** HDMI palette (Off/sharp colour, Color TV, Green, Amber, White), CRT scanlines (off, 25/50/75 % darkening) and the boot splash, applied live and saved in NVS (`GET/POST /api/config`). The wider settings set — volumes (7.3), CPU speed (9.5), input sources (12.3) and the slot map (9.7) — is specified but not implemented in Rev 1; the FPGA ties those off (decision 36).
- **FR5.5 Network Configuration (implemented):** station-mode join with SSID scanning and credentials entry (`GET`/`POST` `/api/wifi`, `GET /api/wifi/scan`, `POST /api/wifi/disconnect`, `POST /api/wifi/reconnect`). When the boot's join fails, or no network is set up, the board raises a WPA2 access point (15.6). On boot it asks DHCP for its last address again (`CONFIG_LWIP_DHCP_RESTORE_LAST_IP`), so on the same network the Web UI stays at the same address.
- **FR5.6 FPGA Update (serial console only):** `FPGA_FLASH` on Port 1 writes a Gowin `.fs` into the SOM configuration flash over JTAG (erase, program, verify, reboot); `FPGA_SRAM` loads one into FPGA SRAM without touching flash. A `.fs` left in SD `/fpga/sram/` is loaded to SRAM once at boot. There is no HTTP upload and no boot-time `/fpga` flash install in Rev 1.
- **FR5.7 Captive portal (not implemented in Rev 1):** a joining device gets an address from the board but no DNS redirect or detection-URL handler exists. Open the Web UI at `192.168.4.1`; the boot splash shows a QR code to join the access point and the address (decision 46). The design target is a portal that opens the page by itself and offers "Join a home network".
- **FR5.8 ESP32 Firmware Update (not implemented in Rev 1):** `partitions.csv` reserves two OTA app slots, but there is no upload path, signature check or rollback trigger in the firmware. Flash over USB-C (BUILDING.md) for now.
- **FR5.9 Two transports (implemented):** the web UI talks to the same API over USB serial (Port 1, Web Serial) or over Wi-Fi (app served by the ESP32); the serial side uses line commands and CRC-32 file packets, not a framed API multiplexer. See "Two transports, one API" below.

**REST API.** Base path `/api`, JSON bodies, errors as `{"error": "<code>", "message": "<text>"}` with an HTTP 4xx or 5xx status. **There is no PIN in Rev 1:** any client that can reach the port can change settings. Uploads are streamed to the SD card (no RAM buffering), at most 33 MB per file (a 32 MB volume plus its header).

| Method and path | Purpose |
|---|---|
| `GET /api/profile` | Active machine profile, motherboard invariants, staged ROM set, and slot 1–7 card assignments |
| `GET /api/status` | IP address, Wi-Fi state, versions, SD space, RTC source, link state |
| `POST /api/input` | Keystrokes, reset, paddles, mouse movement/buttons (`mouse`, `dx`, `dy`, `buttons`), and paced text |
| `GET /api/disks` | Mounts and failures for drive 1, drive 2 and the two slot 7 volumes |
| `POST /api/disks/mount`, `/unmount`, `/boot` | Mount an image, eject, boot a preset (FR5.2) |
| `GET /api/disks/library` | List the disk library (FR5.3) |
| `GET`/`DELETE /api/disks/file` | Download or delete an image |
| `POST /api/disks/upload?name=` | Upload an image |
| `GET`/`POST /api/config` | HDMI video mode, scanlines, splash (FR5.4) |
| `GET`/`POST /api/rtc`, `GET`/`POST /api/ntp` | Clock and time sync |
| `GET`/`POST /api/wifi`, `GET /api/wifi/scan`, `POST /api/wifi/disconnect`, `POST /api/wifi/reconnect` | Station network (FR5.5) |
| `GET`/`POST /api/host` | USB host power |
| `GET`/`POST /api/boot` | Boot preset and splash |
| `GET`/`POST /api/system/debug`, `POST /api/system/reset` | Log level and reset (not the CPU debugger) |
| `GET /api/screen`, `/api/screen/text`, `/api/screen/capture` | Screen mode, text dump and capture |
| `GET /api/live` (WebSocket) | Live screen and telemetry push |

**Two transports, one API (FR5.9).** The same web app and the same `/api` API run over either link; the app picks the transport, everything above it is shared:

| | Mode 1: USB serial | Mode 2: Wi-Fi |
| :--- | :--- | :--- |
| Link | Port 1 USB-C: ESP32 UART0 through the CH340C (the same cable that powers the board) | ESP32 access point or station mode (FR5.5, FR5.7) |
| Web app served from | the PC: GitHub Pages (HTTPS) or a local build (`npm run dev`, localhost) | the ESP32 (`web_assets.h`, FR5.1) |
| Browser | Chrome or Edge on desktop (Web Serial API, needs HTTPS or localhost); not Firefox, Safari or iOS | any |
| Works with Wi-Fi off | yes | no |

- **Framing (implemented):** UART0 also carries the console log and is used for flashing. File traffic uses line commands (`FILE_READ`/`FILE_WRITE`) with CRC-32 and a per-request baud rate (`fpga_serial.c`); there is no COBS framing or framed API multiplexer in Rev 1. Baud rate up to 2 Mbaud (CH340C), about 200 KB/s: a floppy image uploads in under 1 s, a 32 MB ProDOS volume in about 3 min.
- **No reset on connect:** UART0 DTR/RTS drive the ESP32 auto-program circuit, and some operating systems toggle them when a port opens. On Windows (CH340C, Edge) the web app connects without a reset by leaving the lines alone, because a browser's open leaves both asserted and that holds no reset; the first connect after esptool or a tool that opened the port with them off does reset, once. Still to verify on macOS and Linux.
- **PIN:** none in Rev 1; the Wi-Fi side is a trusted-LAN device (15.6).
- **Versions:** the app reads the API version from `GET /status` and refuses or warns on a mismatch, so a GitHub Pages build can be newer than the firmware.


---

## 14.4 Status Display, Diagnostic Blink Codes & Hardware Recovery
The board has **no OLED or other display of its own**: all messages go to the Web UI and the serial console, and the Status NeoPixel (`LED2`) carries the machine state.
- **FR6.1 No OLED (decided):** the Web UI and the serial console replace it. The I2C pins (GPIO 1 and 2) are used for the DS3231 RTC.
- **FR6.2 Wi-Fi setup QR code (implemented on the boot splash):** joined, the splash shows a QR code of the Web UI's address with the board's code after `#`, which signs a phone in; when the join fails it shows a QR code that joins the access point (decisions 45, 46). Not shown on the hi-res splash.
- **FR6.3 Credentials and information:** the Web UI Network page shows the IP address, station state and saved network; the console `wifi` shows the same and the access point. The boot splash shows the network or why the join failed, the address and the board's code (decisions 45, 46); the console `auth` prints the code.
- **FR6.4 Status NeoPixel (works even with the FPGA off):**
  A WS2812C-2427 RGB LED (`LED2`) driven from ESP32 GPIO 17 (`STATUS_LED`) through an inverting NPN stage (`R14` 2.2 kΩ base resistor, `Q11` MMBT3904, `R85` 1 kΩ pull-up of `DIN` to `+5V_MAIN`, as for the Turbo NeoPixel) on `+5V_MAIN` with decoupling capacitor `C40` (100 nF). Firmware must output the inverted WS2812 stream and idle GPIO 17 low (RMT output invert). Replaces previous discrete white Ready and red Error LEDs, freeing GPIO 46.

  | Colour | Meaning | Pattern |
  |---|---|---|
  | Dark | No power, ESP32 in reset or in the ROM bootloader (before about 50 ms), or rev2 main rail off | - |
  | Blue | ESP32 starting (bootloader, then firmware init) | Steady, dim |
  | Amber | Main rail on, CPU held in reset (loading ROM / bitstream) | Slow blink, 1 Hz |
  | Cyan | Station mode only: joining the saved Wi-Fi network at boot; shown for at most about 15 s, then back to green whether or not it connected (on a failed join the access point comes up). Not shown when Wi-Fi is off or in access-point-only mode | Slow pulse (breathing) |
  | Green | System ready, machine running (SD mounted) | Steady, dim |
  | Magenta | Firmware update or SD copy in progress; do not power off | Fast blink, 4 Hz |
  | Red | A fault is reported in the Web UI and the serial log (no ROM, no SD card, etc.) | Steady |
  | Red | FPGA not configured (`FPGA_DONE` low) | Fast blink, 4 Hz |
  | Red | rev2 only: default USB power only; main rail off (hold MENU at power-up to start anyway) | Slow blink, 1 Hz |
  | Red | rev2 only: the supply sagged and the supervisor tripped | Three quick blinks, pause |

  Wi-Fi never changes the running colour: Wi-Fi off, access-point-only (the default, set in the Web UI) and station mode all show green when the system is up. Connection state is shown in the Web UI and the console log, not on the LED.

  Brightness is kept at 10-15 % (about 16-32 of 255): the LED is much brighter than the 0603 indicators. White is not used. Priority when several apply: update (magenta), FPGA error, fault, then the normal states.


  The status header LEDs (4.1.3) show CPU, drive and turbo activity.

- **FR6.5 Front-panel buttons (the whole scheme):** three buttons for the user, each with one primary action on a short press and one secondary on a long press (1 s; RESET uses 2 s so a cold reset is never accidental). The OSD menu these were built around is a non-goal (19.2 item 10), so MENU's menu actions are gone and the buttons keep only their non-OSD roles.

  | Button | Short press | Long press | Notes |
  |---|---|---|---|
  | **RESET** (FPGA pin 163, Bank 4, 🟨 1.5 V, works with ESP32 off) | warm reset (like Ctrl-Reset) | hold 2 s: cold reset (ROM reload, disks re-mounted) | The FPGA times the press. |
  | **MENU** (ESP32 `MENU_BTN`, GPIO 16, 3.3 V) | no action | no action | Rev 1 firmware logs a power-up hold but does not stop the boot (`main.c`); on a weak USB source the hold still starts the main rail (2.2.3.3). |
  | **CAPTURE** (ESP32 `CAPTURE_BTN`, GPIO 15, 3.3 V) | no action in Rev 1 firmware | no action | Configured as an input but never polled; capture is over the API, the console `capture` command, or the Web UI. |

  - **Keyboard equivalents:** Pause (or Ctrl+Pause) reset. `F10`, `F11` and `F12` are not decoded by Rev 1 firmware; capture has no key binding.
  - **Functions with no dedicated button:** cold reset (RESET long press), Wi-Fi join, USB host power and **CPU speed (turbo)** (Web UI *CPU Speed* dialog, or the console `turbo` command). FPGA reconfigure is automatic (the ESP32 pulses `RECONFIG_N` after a failed boot); the JTAG lines are released by the physical `JP1` selector, not by firmware. There is no WPS or Bluetooth pairing in Rev 1, and no key or button selects the CPU speed.
  - **Development buttons, not for the user:** BOOT (GPIO 0, USB bootloader with EN) and EN (ESP32 reset). Mount them where they are reachable but not on the front edge.


- **FR6.6 Power-on self-test (separate image):** the unattended self-test is a separate FPGA image (`selftest.fs`) and firmware build (`SELFTEST 1`), not part of the normal `q2e` image; its tests, criteria and screen layout are in `Documents/Guides/SELFTEST.md` (single source for that matrix). The normal image runs no POST and sends no `OP_POST`; Copper detects a running FPGA by the SPI telemetry magic byte `0xA2`, and `FPGA_DONE` (GPIO 40) tells "did not configure" from "configured but no link".
  - **On demand:** flash the self-test image, or run the Web UI/console checks (microSD, DS3231 RTC, PSRAM, Wi-Fi) that Copper performs itself. The ROM's own self-test (Ctrl + Open-Apple + Closed-Apple + Reset) is unchanged.
  - **Not tested:** audio, composite and TMDS signal quality (would need loopback hardware).

---

## 14.5 Screen Capture, Memory Dump & Cheat Trainer
Screen capture is implemented; the memory dump, cheats and pause are the design target and are **not built in Rev 1**.
- **FR7.1 Screen capture (implemented):** Copper reads the Apple's own video RAM 32 bytes at a time over the SPI capture path (`Q2E_CMD_VRAM_CAP` 0x40), renders the active mode with the NTSC rules and saves a PNG (BMP if smaller) in `/captures`. In text mode a plain-text screen dump is saved too. There is no frame buffer to read and the Apple does not need to be paused. Entry points: `GET /api/screen/capture`, the console `capture` command and the Web UI.
- **FR7.2 128 KB memory dump (not implemented):** the design reads main and aux RAM plus the soft-switch state and saves one file in `/dumps`. The CPU registers cannot be read (external chip), so a dump would be a memory image, not a save state.
- **FR7.3 Cheats (not implemented):** the design searches a RAM snapshot, then locks up to 8 addresses through FPGA read-override slots and stores them per image in `/cheats/<image>.json`. No override-slot mechanism exists in Rev 1.
- **FR7.4 Memory load and one-shot pokes (not implemented):** writing RAM back needs the FPGA to master the SRAM bus (the SoftCard mechanism, 9.3). Not built.
- **FR7.5 Pause (not implemented):** the design stops PHI2 while the capture controls are open. No pause command exists.
- **Cost (design target):** about 0.2-0.4 K LUTs and no BRAM.

---
## 14.6 Firmware Updates, Cryptographic Verification & Network Security

- **The board's code** guards the network side (decision 46): 8 random characters per board, without 0/O or 1/I/L, stored in NVS. Every HTTP API request and the live socket must carry it; it is shown on the boot splash and printed by the USB console's `auth`. The USB console needs none: it is physical access. Only the USB console can turn the requirement off (`auth off`) or rotate the code.
- The access point (SSID `Apple2e-Q20K`, WPA2) comes up only when the boot's join fails or no network is set up, and its passphrase is the board's code, so its clients are let into the API without sending the code again. Station mode joins a user network.
- The aim is to keep others on the network from interfering with the user, not to resist a determined attacker: there is no attempt limit (guessing 40 bits over HTTP is not practical), no user accounts, roles or second factor, and HTTP is not encrypted, so the code crosses the home network in clear.
- Secure boot is not enabled (`CONFIG_SECURE_BOOT` unset) and bitstreams are not signed; `FPGA_FLASH` checks only the Gowin header and the GW2A-18 IDCODE. Flash encryption is off.
- The machine makes no connections to the internet except SNTP and the user's own Telnet/BBS sessions.
