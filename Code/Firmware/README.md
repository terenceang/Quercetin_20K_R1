# Copper (ESP32-S3) — Complete MCU Architecture & Function Specification

**Copper** is the microcontroller companion to **Silicon** (the Gowin GW2A-LV18 Tang Primer 20K FPGA module). Together, they form Project Quercetin //e 20K (Q2e).

While Silicon clocks the external physical WDC 65C02 processor and implements the Apple //e MMU, IOU, video generator, and HDMI audio sample generator, **Copper** handles all external I/O, mass storage emulation, network connectivity, user interface, and peripheral bridge services.

---

## 1. System Overview & Hardware Architecture

### Hardware Target
- **MCU**: Espressif ESP32-S3 (Dual-core Xtensa® 32-bit LX7 @ 240 MHz)
- **Module / Board**: ESP32-S3-WROOM-1-N16R8 (16 MB flash, 8 MB octal PSRAM) soldered on the Rev 1 mainboard
- **Flash Memory**: 16 MB Quad SPI Flash
- **RAM / PSRAM**: 512 KB internal SRAM + 8 MB octal PSRAM (GPIO 35-37 dedicated to PSRAM)
- **Connectivity**: 2.4 GHz Wi-Fi 4 (802.11 b/g/n) & Bluetooth 5 (LE)
- **Primary Storage**: Native SDMMC host in 1-bit mode (CLK 8, CMD 3, D0 7; 20 MHz, FATFS mounted at `/sdcard`)
- **PlatformIO Board Target**: `esp32-s3-wroom-1-n16r8` (defined in `boards/esp32-s3-wroom-1-n16r8.json`, 16 MB Flash QIO, 240 MHz CPU, 8 MB octal PSRAM)

### Flash Memory Map (16 MB, `partitions.csv`)

The partition table is defined once in [`partitions.csv`](partitions.csv) and rendered in [PRD 13](../../Documents/PRD/13-mcu-firmware.md).

### Copper's Responsibilities at a Glance
1. **Power & Boot Sequencer**: Monitors `FPGA_DONE` (GPIO 40), probes JTAG IDCODE (`0x0000081B`, GW2A-18), mounts MicroSD FATFS at `/sdcard`, reads `/sdcard/A2CONFIG.TXT`, dynamically stages ROMs into FPGA DPRAMs (`a2_rom.c`), initializes DDR3 drive caches over SPI, and releases the 65C02 CPU.
2. **Dynamic ROM Staging**: The FPGA images and bundles carry no ROMs. The user keeps the common ROM dumps beside the bundle; `Tools/flash_bundle.py` picks the ones the profile needs, checks each CRC against `roms.csv`, converts them and uploads them to SPIFFS (`/spiffs/roms/*.rom`). At every boot Copper stages those into the FPGA over SPI (`cmd 0x47`) before releasing the CPU (decision 58).
3. **Disk Storage Emulation**:
   - **Slot 6 Floppy (Disk II)**: Pre-loads raw WOZ bitstreams over 28.6 MHz SPI (`cmd 0x30`) into DDR3 Region 1 (`0x0040_0000`).
   - **Slot 7 Hard Disk (ProDOS)**: Streams 512-byte blocks on-demand over SPI (`cmd 0x38`) directly into DDR3 Region 4 (`0x0200_0000`) in <0.6 ms per sector.
4. **Silicon Interconnect**: High-speed SPI slave operating at 28.636 MHz with 64-byte frame DMA transfers.
5. **Interactive REST API & Embedded Web Portal**: Single-file React 19 companion application gzipped and embedded in flash (`include/web_assets.h`), served on HTTP port 80, supporting profile discovery (`/api/profile`) and mouse event streaming.
6. **Real-Time Video Capture**: Reads Apple //e VRAM shadow over SPI (`cmd 0x40`) and streams PNG (BMP if smaller) screenshots via `/api/screen/capture`.
7. **Network & SNTP Time**: Wi-Fi station connectivity, SNTP network time sync, and hardware synchronization with on-board DS3231MZ RTC (I2C SDA 1, SCL 2). The DS3231 is the only clock: NTP and the web UI set it, and it is sent to Silicon (`cmd 0x25`, 8 BCD bytes) before the 65C02 leaves reset and every second after. Silicon keeps a copy and no calendar (PRD 8.5).
8. **Serial Console & High-Speed Disk Uploads**: Multi-baud serial console supporting 115,200 baud commands, 1,000,000 baud floppy uploads, and 2,000,000 baud hard disk uploads.
9. **Virtual Super Serial Card (slot 1)**: the 6551 ACIA lives in Silicon; Copper owns the line — a Hayes AT interpreter and telnet client (`src/ssc_modem.c`) that paces bytes to the card at the programmed baud rate, so BBS software runs with no PC attached (PRD 15.2).
10. **Input Subsystem (Keyboard, Paddles & Mouse)**: Streams keystrokes, game paddles, resets, and mouse events (`0xFF 0x05`, `[buttons, dx, dy]`) directly to Silicon's `input_controller.v`.

---

## 2. Disk Subsystem — Function & Protocol

Copper serves two distinct disk paths: **floppy (Disk II, Slot 6)** and **hard disk (ProDOS block device, Slot 7)**.

### The Two Paths at a Glance

| Aspect | Floppy (Disk II, Slot 6) | Hard Disk (ProDOS, Slot 7) |
| :--- | :--- | :--- |
| **Interface Level** | Nibble-level, software-timed | Block-level, driver-mediated ($42 command) |
| **Data Unit** | 6,656-nibble track | 512-byte block |
| **FPGA Storage** | DDR3 Region 1 (`0x0040_0000`) | DDR3 Region 4 (`0x0200_0000`) |
| **Streaming Mechanism**| Whole image pre-load via SPI `0x30` | On-demand 512-byte sector stream via SPI `0x38` |
| **Fetch Latency** | 440 ms whole-disk pre-load | **<0.6 ms** per 512-byte sector |
| **CPU Read Latency** | **<1 µs** (reads directly from FPGA BRAM) | Bus speed (~65-100 KB/s @ 1 MHz) |
| **Supported Formats** | `.woz` (bit-accurate), `.dsk`, `.po` | `.hdv`, `.2mg`, `.po` (up to 32 MB / 65,535 blocks) |
| **Mount Validation** | Rejects non-WOZ files and images > 1 MB (`400` from `/api/disks/mount`) | Rejects sizes that are not whole 512-byte blocks, exceed 65,535 blocks, or `.2mg` files not in ProDOS order |

An eject is a `0x30` frame with a **non-zero, even** byte count and the BAD
flag (the FPGA ignores a zero-count frame, and the store's byte-pairing carries
a half word between frames, so an odd count corrupts the next upload —
`a2_disk_eject_woz`, `Documents/Guides/BOOT_SEQUENCE.md` §7.1).

### Performance Benchmarks (Measured on Rev 1 Hardware)

| Operation | Image Size | Measured Time | Notes |
| :--- | :--- | :--- | :--- |
| **PC $\to$ SDCard: DOS 3.3 (`DOS33.woz`)** | 234 KB | **2.59 s** | Over USB Serial at 1,000,000 baud with CRC32 verification. |
| **PC $\to$ SDCard: Total Replay (`TotalReplay.hdv`)** | 32 MB | **219.58 s** (3m 39s) | Over USB Serial at 2,000,000 baud with CRC32 verification. |
| **SDCard $\to$ DDR3: Floppy Stream (Slot 6)** | 234 KB | **440 ms** | Streamed over 28.6 MHz SPI to DDR3 Region 1 (`0x0040_0000`). |
| **SDCard $\to$ DDR3: HD Sector Fetch (Slot 7)** | 512 bytes | **<0.6 ms** | On-demand block DMA into DDR3 Region 4 (`0x0200_0000`). |

---

## 3. Silicon-Copper SPI Interconnect Protocol

The SPI bus runs at **28.636 MHz** with Copper configured as an ESP-IDF SPI slave and Silicon (FPGA) as the SPI master. All transactions use fixed 64-byte DMA frames.

### SPI Command Packets

The wire definition is [`src/q2e_protocol.h`](src/q2e_protocol.h) and its Verilog
mirror [`../RTL/src/q2e_protocol.vh`](../RTL/src/q2e_protocol.vh);
`Tools/check_ssot.py` fails if the two disagree. Byte 0 of a frame is the
opcode, the rest is payload.

| Opcode | Name | Direction | Description |
| :--- | :--- | :--- | :--- |
| `0x00` | `Q2E_CMD_POLL` | Copper → Silicon | No command; the frame still returns telemetry. |
| `0x01`–`0x1E` | `Q2E_CMD_KEY_MIN`…`KEY_MAX` | Copper → Silicon | Streaming keystroke bytes: the opcode is the count, so 1…30 ASCII codes follow. |
| `0x20` | `Q2E_CMD_DISK_CTRL` | Copper → Silicon | HD drive present (`b3[1:0]`) and read-only (`b3[3:2]`) flags plus both HD block counts (`b4..b7`). (`b1..b2` are legacy floppy flags ignored by the FPGA, which uses `0x30` upload flags.) |
| `0x25` | `Q2E_CMD_RTC_SYNC` | Copper → Silicon | 8 BCD bytes (hundredths, seconds, minutes, hours, dow, day, month, year) loaded into Silicon's copy of the time, read by the No-Slot Clock and the slot-2 clock card, then the last write sequence seen. Sent every second. A time the //e sets comes back in telemetry bytes 54 to 63. |
| `0x30` | `Q2E_CMD_WOZ_CHUNK` | Copper → Silicon | Floppy chunk: drive, 20-bit address, length, flags, then up to 54 bytes of WOZ bitstream into DDR3 Region 1 (`0x0040_0000`). |
| `0x38` | `Q2E_CMD_HD_CHUNK` | Copper → Silicon | ProDOS block chunk: drive, block, word offset/count, flags, then up to 56 bytes into DDR3 Region 4 (`0x0200_0000`). Silicon requests it through telemetry. With flag `Q2E_HD_FLAG_FB` (`0x04`) the words are splash framebuffer pixels in Region 3 instead (word `{block, offset}`, a chunk never crossing 256 words). |
| `0x40` | `Q2E_CMD_VRAM_CAP` | Copper → Silicon | Capture request: 16-bit address plus the aux flag; Silicon answers with 32 bytes at telemetry offsets 16–47. |
| `0x41` | `Q2E_CMD_SPLASH_DATA` | Copper → Silicon | Boot-splash RAM write: 16-bit address, count, then bytes (main RAM only, while RESB is low). |
| `0x42` | `Q2E_CMD_SPLASH_MODE` | Copper → Silicon | Forces the splash's mixed hi-res display until RESB rises. |
| `0x43` | `Q2E_CMD_VIDEO_CFG` | Copper → Silicon | HDMI video setting, one byte `{scanl[1:0], vmode[2:0]}` (`q2e_video.h`). Silicon echoes it in telemetry byte 10 bits 4..0, with bit 5 set when the image has the register. Copper resends while the echo differs, so the setting survives an FPGA reload. Not cleared by RESB. |
| `0x44` | `Q2E_CMD_FB_CTRL` | Copper → Silicon | b1 bit 0: show the 720 x 480 splash framebuffer instead of the //e picture. Taken only while the CPU is held; cleared when it runs (decision 45). |
| `0x46` | `Q2E_CMD_FB_PAL` | Copper → Silicon | Splash palette: b1 first index, b2 count (up to 20), then r, g, b per entry. |
| `0x45` | `Q2E_CMD_SYS_RUN` | Copper → Silicon | Boot handshake, b1 bit 0: 1 = release the CPU, 0 = hold it. The FPGA holds the CPU from configuration until the first release, and before every release it writes zero over the //e's warm-start vector (`$03F2-$03F4`) through the SoftCard's injected-cycle master, so the release is a **cold start** (the ROM rescans the slots). A failsafe releases the CPU 18.7 s after configuration if Copper never answers. `Documents/Guides/BOOT_SEQUENCE.md`. |
| `0x47` | `Q2E_CMD_ROM_STAGING` | Copper → Silicon | Dynamic ROM staging into FPGA DPRAMs: b1 = `rom_id` (0=Sys, 1=Char, 2=Disk2, 3=SSC, 4=Mouse, 5=Thunderclock, 6=Diag U11, 7=Diag U9, 8=Grappler+), b2/b3 = addr LO/HI, b4 = count (1..56), b5.. = data bytes. |
| `0x48` | `Q2E_CMD_AUDIO_CFG` | Copper → Silicon | Audio settings, b1: bit 0 drive sound, bit 1 analog (jack/DAC), bit 2 HDMI audio. Echoed in telemetry byte 11 bits 1..0 (bit 2 of the byte = the image has the register) and byte 7 bits 6..7 for HDMI. Copper resends while the echo differs. Not cleared by RESB. |
| `0x49` | `Q2E_CMD_SPEED_CFG` | Copper → Silicon | CPU speed, b1: bits 1..0 = rate (`Q2E_SPD_1M` 1.023 MHz, `_358` 3.58 MHz, `_716` 7.16 MHz), bit 2 = `Q2E_SPD_SLOW_DISK`, hold 1.023 MHz while the Disk II motor runs (and ~1 s after). Silicon echoes bits 1..0 and 2 in telemetry byte 1 (bit 3 = it has this register). The rate is taken at a cycle boundary and slot/`$C0xx` cycles stay at Apple timing. Not cleared by RESB. |
| `0x4A` | `Q2E_CMD_RAM_CFG` | Copper → Silicon | RamWorks III memory size, b1 bits 2..0 = `Q2E_RAM_*` (`0` 64 KB, `1` 256 KB, `2` 512 KB, `3` 1 MB, `4` 4 MB, `5` 8 MB, `6` 16 MB default). Masks `$C073` bank writes so Apple II software sees the configured capacity. Not cleared by RESB. |
| `0x60` | `Q2E_CMD_SSC_TX` | Copper → Silicon | Super Serial Card: b1 = count (1..28), b2..b29 = bytes into the card's receive FIFO. |
| `0x61` | `Q2E_CMD_SSC_RX` | Copper → Silicon | Read the card's 6551: the answer rides this frame's window as `{count, status, command, control}` then up to 28 bytes the Apple wrote. Also clears the card's attention latch. |
| `0x62` | `Q2E_CMD_SSC_LINE` | Copper → Silicon | Modem status lines into the card: bit 0 DCD, bit 1 DSR. DTR and the baud code come back in `0x61`. |
| `0x65` | `Q2E_CMD_PRN_READ` | Copper → Silicon | Grappler+ parallel printer FIFO drain: answers in the capture window with `{count (0..28), data...}`. |
| `0xFE` | `Q2E_PKT_LEADER_KEY` | Copper → Silicon | Key packet inside the keystroke stream: `0xFE, ascii & 0x7F, buttons & 0x07`. |
| `0xFF` | `Q2E_PKT_LEADER_SPECIAL` | Copper → Silicon | Sub-command: `0x01` gamepad (buttons, pdl0, pdl1), `0x03` reset, `0x04` all keys up, `0x05` mouse (`0xFF, 0x05, buttons, dx, dy`). |

The 64-byte telemetry frame Silicon returns is described by the `Q2E_TEL_*`
offsets and bit masks in the same two files.

Two of those bits are the **pairing fields** (revision 1): telemetry byte 10 bit
6 (`Q2E_TEL_SYS_VERSIONED`) says the image carries them at all, and byte 5 bit 1
(`Q2E_TEL_FLAG_IMAGE_DEVELOPER`) says it is the `q2e_developer` bitstream rather
than `q2e`. Byte 5 bit 2 (`Q2E_TEL_FLAG_FB_PRESENT`) says the image has the
splash framebuffer; without it the firmware draws the hi-res splash, so a
framebuffer chunk never reaches an older image's HD volume. The firmware compares them on the first telemetry frame and names a
mismatch instead of letting it look like a hardware fault, and reports them as
`proto` and `image` in `GET /api/status` and in the console's `status`.

An image older than the fields reads 0 in both, so it is never mistaken for a
mismatch — the firmware simply has nothing to compare. That is why the marker
matters more than the flag: `proto: 0` in `/api/status` means "this bitstream
predates the check", not "all is well".

Driving those two constants is deliberately minimal: the release build has 0.156
MHz of `clk_bus` margin (114.702 against 114.546), so anything that re-places the
design can tip the timing gate. A two-bit revision *field* in byte 5 was tried
first and cost 10 % — see the note in `src/q2e.v`. If `build.ps1` fails on
`clk_bus`, that is this, not the pairing change: the design needs timing closure
before it can absorb further edits.

---

## 4. Embedded Web Management Portal & REST API

Copper runs an embedded HTTP/1.1 server (`esp_http_server`) on port 80.

- **Stack**: React 19 + TypeScript + Vite, bundled via `vite-plugin-singlefile` and gzipped into [`include/web_assets.h`](include/web_assets.h). The header records the gzipped size it was built with; `npm run export` in `Code/Web` regenerates it.
- **Gzip Delivery**: The root handler (`GET /`) sets `Content-Encoding: gzip` and streams `web_index_html_gz` directly from flash.
- **Retro Monospace Fallback**: Accessible at `GET /retro`.

### REST API Endpoints

**The route table is [`Code/Web/README.md`](../Web/README.md#rest-api-reference-port-80).**
It is the only complete copy: the routes themselves are one array in
[`src/a2_api.c`](src/a2_api.c) (`a2_api_routes[]`), and both HTTP and the USB
console dispatch through it, so every route behaves identically on both links.
Adding a route there and to that table is the whole change.

Two behaviour notes that the route table does not carry:

- **Authentication (Optional).** Web API token authentication is optional. When enabled,
  `/api/*` requests need the board's code as `X-A2-Token`, and `/api/live` needs `?token=`:
  4 characters without 0/O or 1/I/L, shown on the boot splash under the address and printed by
  the console's `auth` command. Users can toggle token requirements on or off, set a custom 4-character
  code, or rotate the token directly in the Web UI **Config → Web API Token** menu, or via `GET/POST /api/auth`.
  When enabled, the splash screen displays `CODE <token>` and opens `http://<ip>/#t=<token>`.
  When disabled (open local access), the splash screen displays a direct link without code.
  The USB serial console is always exempt.
  (`/`, `/retro`) stay public so the UI can load and ask (decisions 46, 55).
- **`?async=1`.** A route whose work takes seconds — `POST /api/disks/mount`,
  `/unmount`, `/boot`, `POST /api/wifi`, `GET /api/wifi/scan`, `POST /api/ntp`,
  `POST /api/system/reset` — answers `202 {"job":N}` when asked, and `/api/status`
  reports `job: {id, state, status}` until it finishes. Without the flag the
  answer is synchronous, exactly as before.
- `POST /api/disks/upload?name=` refuses a body smaller than 256 bytes or larger
  than 34 MB, checks the card has room for it, and replaces the image only after
  the new copy has been written through. A failed upload leaves the old image alone.
- `POST /api/disks/mount` takes a bare file name (resolved inside `/sdcard/Disks`)
  or an absolute path that must start with `/sdcard/Disks/`. Slot 6 writes its
  image back in place, so nothing outside the disk folder is mountable over the
  API; the USB console keeps the unrestricted form for bench work.

---

## 5. Serial Console Commands

Available on the USB serial console (`COM49` @ 115,200 baud, 8N1). The same
console is reachable over the network as `/api/live` (WebSocket), except the raw
transfer commands, which are USB only.

**Machine**

- `status` — CPU, clock, keyboard strobe, DDR3 and video mode telemetry.
- `mode` — Video mode, page, character set and dimensions in detail.
- `reset` / `coldreset` — Cold reset (Open-Apple + Reset): the //e rescans the
  slots and autoboots.
- `ctrlreset` — Warm Ctrl-Reset: the running program keeps its state.
- `type <string>` — Types a string into the keyboard strobe (Return included).
- `capture [<dir>|usb]` — Screenshot to `/sdcard/captures` (default) or as a
  frame on this port.
- `mem <hexaddr> <hexlen> [1]` / `hgr` — Dumps main RAM, aux RAM with the `1`,
  or hi-res page 1, as hex. A live capture reads the display windows
  (`$0400-$0BFF`, `$2000-$5FFF`) and the DDR3 aux windows; the rest of U11 (the
  language card and the CPU-only ranges) is only reachable while the CPU is
  halted, through `dbg peek` — so on the release image (`rev1`) those ranges
  read `00`.
- `rw [bank]` — Read the selected RAMWorks bank from telemetry; with the
  developer image (`rev1-developer`), set it (0-15) through the `$C073` latch.
  1 MB: bank 0 is the video bank, banks 1-15 are CPU-only DDR3. The bank
  survives RESET and clears on power-up. `rw <bank>` is refused on the release
  image, which has no `DBG_POKE` to write the latch with.
- `dbg halt|cont|step [cycle]|regs|status|peek <addr> [bank] [len]|poke <addr> <bank> <bytes>`
  — The RTL debugger (`src/debug_ctrl.v`). `bank` is `0` main, `1` aux,
  `2` main window, `3` aux window; `peek`/`poke` auto-halt. `regs` gives the
  full register image only when a breakpoint caught the machine; a plain halt
  reports PC. **Not built in the release image** (`Q2E_DEBUGGER` unset):
  there the command answers "dbg: not built in the release image".
- `video [off|color_tv|green|amber|white]` and `scanl <0|25|50|75>` — HDMI video mode and
  scanline darkening. `video` alone prints the wanted and the reported setting. Saved in NVS
  (namespace `board`, key `vcfg`), so it survives a power cycle; the SPI task resends it
  until the FPGA echoes it, so it also survives a bitstream reload.
- `turbo [off|1|3.58|7.16]` and `turbo slow [on|off]` — CPU speed, and whether the machine
  drops to 1.023 MHz while the Disk II motor runs (plus a ~1 s tail, PRD 6 FR1.1). `turbo`
  alone prints the wanted and the FPGA-reported setting. Saved in NVS (namespace `board`,
  key `spd`), so it survives a power cycle; the SPI task resends it until the FPGA echoes
  it, so it also survives a bitstream reload. The Web UI's **CPU Speed (Turbo)** dialog is
  the same setting (`/api/config`). An FPGA image without the `0x49` register answers
  `absent` and stays at 1.023 MHz.
- `ram [64kb|256kb|512kb|1mb|4mb|8mb|16mb]` — RamWorks III auxiliary memory size (`0x4A`).
  `ram` alone prints the active size. Saved in NVS (namespace `board`, key `ram`, defaulting
  to the profile's `Q2E_PROFILE_RAM`), sent to the FPGA on boot/reload/change, and mirrored
  in the Web UI **CPU Speed (Turbo) → RamWorks III Memory** selector (`/api/config`).
- `splash <0|1>` — Boot splash off or on, saved in `A2CONFIG.TXT` for the next
  boot. With no custom artwork and an FPGA image that has the framebuffer, it is
  the 720 x 480 splash (`src/splash_fb.h`, made by `tools/gen_splash_fb.py`): the
  wordmark, a status row that is three icons and nothing else —
  a Wi-Fi fan, an NTP clock and the turbo bolt, each carrying its state in its
  colour (green good / 1.023 MHz, orange pending / 3.58 MHz, red failed /
  7.16 MHz) — then the note line, the seven slot lines, the clock line, the
  address with a QR code, and the version footer (decisions 45 and 62). The disk
  has no indicator there any more, only its drive lines. Custom artwork is
  `/spiffs/splash.hgr` (160 rows of 40 hi-res bytes in y order) on the SPIFFS
  `storage` partition, drawn as the hi-res splash, as is the built-in
  `src/splash_hgr.h` on an older FPGA image. The Web UI's **Boot Splash** section
  replaces it through `/api/splash` (decision 40).

**Disks**

- `disks` — Mount status of Slot 6 D1/D2 and Slot 7 HD1/HD2, head position and
  the Disk II diagnostic bits, then the images in `/sdcard/Disks`.
- `mount <s6d1|s6d2|s7d1|s7d2> <filename>` — Mounts an image from
  `/sdcard/Disks` (or an absolute path).
- `unmount <s6d1|s6d2|s7d1|s7d2>` — Ejects a drive unit.
- `boot <dos33|prodos|totalreplay>` — One-click preset mount and cold boot.
- `rm <file>` / `del <file>` — Deletes an image from `/sdcard/Disks`. A disk that is in a drive is refused: eject it first.
- `speed` / `benchmark` — 2 MB microSD read/write benchmark.

**Network, clock, power**

- `wifi` — Station status (SSID, RSSI, IP) and the access point. The access
  point comes up only when the boot's join fails or no network is set up, and
  stays up until the next boot; its WPA2 passphrase is the board's code (`auth`),
  and the splash shows a QR code to join it (decision 46).
- `wifi_connect <ssid> [password]` — Try a network; it is saved once it gives an
  address.
- `wifi_disconnect` / `wifi_scan` — Leave the network; list networks in range.
- `rtc` / `rtc_sync [tz]` — Read the DS3231MZ; program it from system time. The
  `tz` offset is saved in NVS (`board`, key `tz`) and reused, so the RTC's wall
  clock is a per-board setting rather than the build's default. There is no DST
  rule: shift the offset twice a year.
- `ntp` / `ntp_sync [server]` — NTP state; sync now and program the RTC.
- `host [on|off]` — Port 2 (J11) USB host 5 V switch and overcurrent fault. `GET /api/host` also
  reports the stack state and connected keyboard / mouse / gamepad counts and paddle values.
  Devices (HID keyboard, mouse, gamepad, X-Input pad) are described in PRD decision 63.
- `modem [status]` — Super Serial Card (slot 1) and virtual modem state: online,
  peer, baud, DTR/DCD/DSR, the 6551 registers and the ring depths.
- `modem dial <host[:port]>` / `modem hangup` / `modem at <AT…>` — Queue a Hayes
  line for the modem exactly as if it had been typed on the //e. The results
  (`OK`, `CONNECT 9600`, `NO CARRIER`) appear **on the //e**, where an AT
  terminal expects them; this console only starts the session.
- `printer [clear]` — View the captured Grappler+ parallel printer buffer, or clear it.
- `debug [level]` / `loglevel [level]` — View or set the log level (`none`,
  `error`, `warn`, `info`, `debug`, `verbose`, `on`, `off`, or `0`–`5`).
- `auth [status|on|off|rotate|set <token>]` — Configure the web API token requirement.
  When enabled, HTTP clients send it as `X-A2-Token` (or `?token=` for `/api/live`, whose
  handshake cannot carry a header). The token can also be viewed, toggled, or customized
  directly in the Web UI Config menu or via `/api/auth`.

**Raw transfers (USB only)**

- `api <id> <METHOD> <path>[?query] [body]` — Invoke any REST route over USB and
  get the reply framed (this is how the Web UI works over serial).
- `FPGA_SRAM <bytes> <crc32> <checksum> <baud>` / `FPGA_FLASH …` — Load a `.fs`
  into SRAM or the SOM flash over JTAG.
- `FILE_READ <path> [baud]` / `FILE_WRITE <path> <len> <crc32> <baud>` — Pull or
  push a file at a raised baud rate, in 4 KB packets that each carry a CRC32, so only a bad packet is sent again (`Tools/q2e_transfer.py`, `upload_disk_file.py`, `download_disk_file.py`; `test_transfer.py` is the check). An upload goes to `<path>.tmp` and is read back from the card before it replaces the file, so a failed one leaves the old file alone. A disk in a drive can't be replaced: eject it first.

- Any other line is ignored with a warning. Only `type <text>` (and `hello`) reach the //e as keystrokes, followed by Return.

---

## 5.1 Modular Machine Profiles & Dynamic ROM Staging

Copper firmware integrates with Quercetin //e's modular slot architecture and dynamic ROM staging subsystem:

- **Active Profile Reporting (`GET /api/profile`)**:
  Reports active profile name, description, active card telemetry bitmask, motherboard invariants (RamWorks III 1MB, No-Slot Clock, active ROM set, staged status), and populated cards for Slots 1–7.
- **Dynamic ROM Staging on Boot (`src/a2_rom.c`)**:
  Before releasing the 65C02 CPU, Copper iterates through required ROM payloads and stages them over SPI (`cmd 0x47`, `Q2E_CMD_ROM_STAGING`):
  - `Q2E_ROM_ID_SYS` (`0x00`): 16 KB System ROM ($C000–$FFFF)
  - `Q2E_ROM_ID_CHAR` (`0x01`): 4 KB Character Font ROM
  - `Q2E_ROM_ID_DISK2` (`0x02`): 256 B Slot 6 Disk II Boot ROM ($C600–$C6FF)
  - `Q2E_ROM_ID_SSC` (`0x03`): 2 KB Slot 1 Super Serial Card ROM ($C100/$C800)
  - `Q2E_ROM_ID_MOUSE` (`0x04`): 2 KB Slot 4/2 Apple II Mouse Card ROM ($Cs00)
  Only the ROMs of cards in the profile (`Q2E_ACTIVE_CARDS_MASK`) are staged, also Thunderclock (`0x05`) and the diagnostic card U11/U9 (`0x06`/`0x07`). The one source is SPIFFS, `/spiffs/roms/<file>.rom`, written by `Tools/flash_bundle.py` (decision 58).
- **Profile Configuration Header (`src/q2e_cards_cfg.h`)**:
  Generated by `Tools/apply_profile.py --profile <name>`. Defines `Q2E_PROFILE_NAME`, slot assignments, and telemetry mask `Q2E_ACTIVE_CARDS_MASK`.
- **Unified Machine Bundles (`Release/Bundles/`)**:
  Firmware and bitstream are packaged together using `Tools/bundle.py` and flashed simultaneously using `Tools/flash_bundle.py`.

---

## 6. Build & Flash Instructions

PlatformIO with ESP-IDF framework:

```powershell
cd Code/Firmware

# Build firmware binary (release image; pair it with q2e):
pio run -e esp32-s3-wroom-1-n16r8

# Upload firmware to ESP32-S3:
pio run -e esp32-s3-wroom-1-n16r8 -t upload --upload-port COM49

# Developer image (builds with -DQ2E_DEBUGGER: a2_dbg client, dbg/rw console
# commands, Ctrl+B, and the debugger pane in the Web UI):
pio run -e esp32-s3-wroom-1-n16r8-developer
pio run -e esp32-s3-wroom-1-n16r8-developer -t upload --upload-port COM49

# Open serial monitor:
pio device monitor -p COM49 -b 115200
```
