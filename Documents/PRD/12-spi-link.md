# 12. Silicon-Copper SPI Link

> Part of the Q2e PRD, see [index](00-index.md).

> **Implementation Status (2026-11-02):**
> The 28.636 MHz hardware SPI link is fully **IMPLEMENTED & VERIFIED** on physical hardware.
> Operating with 64-byte frame DMA transfers, it achieves an error-free throughput of ~3.5 MB/s.
> Implemented and verified production opcodes:
> - `0x00`: Poll.
> - `0x01`-`0x1E`: Input bytes, the opcode being their count. `0xFE` (key) and `0xFF` (gamepad, RESET key, keys up, mouse `0x05`) lead packets inside these bytes.
> - `0x20`: Disk control (slot 7 presence and sizes, read status).
> - `0x25`: No-Slot Clock sync.
> - `0x30`: Floppy track stream push (WOZ bitstream into DDR3 Region 1 in 440 ms).
> - `0x38`: On-demand ProDOS 512-byte block streaming into DDR3 Region 4 (<0.6 ms service time).
> - `0x39`: 16 words of a disk from DDR3, returned in the telemetry's data bytes (write-back).
> - `0x40`: 32-byte RAM capture readback, main or aux.
> - `0x41`, `0x42`: Boot splash data and mode.
> - `0x43`: HDMI video setting (palette and scanlines).
> - `0x44`, `0x46`: Boot splash framebuffer on/off and palette (decision 45).
> - `0x45`: Boot handshake: hold or release the CPU.
> - `0x47`: Dynamic ROM staging: stream ROM bytes to FPGA DPRAMs before CPU release.
> - `0x50`-`0x58`: Debugger (halt/cont/step/breakpoints/peek/poke/trace/regs). **Absent in the release image `q2e`** (decision 38): the opcodes are still decoded but there is no debugger block to answer, so they have no effect. The developer image (`q2e_developer`) answers them.
> - `0x60`-`0x62`: Super Serial Card: bytes to the card, the 6551 register/byte readback, and the modem lines.
>
> **Single Source of Truth (SSOT):**
> Canonical protocol definitions, opcodes, telemetry byte offsets, and bitfield masks are defined in:
> - C / C++: `Code/Firmware/src/q2e_protocol.h`
> - Verilog: `Code/RTL/src/q2e_protocol.vh`

## 12.1 High-Speed Inter-Chip SPI Slave Interface (Silicon Engine)

The link may use a 12-pin PMOD-style connector (SCK, MOSI, MISO, CS, INT, plus an optional reset line) or direct board traces.

| Signal Name | Tang Primer 20K SO-DIMM pin (ball) | ESP32-S3 Pin | Function |
|---|---|---|---|
| `SPI_SCK` | 194 (P7) | GPIO 10 | Master clock (up to 40 MHz) |
| `SPI_MOSI` | 192 (R7) | GPIO 13 | Master Out, Slave In |
| `SPI_MISO` | 92 (G11) | GPIO 11 | Master In, Slave Out |
| `SPI_CS` | 86 (J12) | GPIO 12 | Chip select: the FPGA clocks one 64-byte frame per assertion (12.2) |
| `COPPER_IRQ` | 90 (H12) | GPIO 21 | Ready / attention from Copper to Silicon (protocol in 12.2) |

The FPGA-side pins are from the full pin plan in 4.1.2; the ESP32 side is in the pin map in chapter 13.


---

## 12.2 Inter-Processor SPI Link Protocol & Command Handshake

The FPGA (Silicon) is the SPI master and the ESP32-S3 (Copper) the slave: mode 0, MSB first,
SCK = `clk_bus`/4 = 28.6 MHz. Copper always keeps one 64-byte transaction queued and raises
`COPPER_IRQ`; the FPGA clocks exactly one frame, then waits for the IRQ to drop (236 us timeout)
before the next.

- **One frame is 64 bytes in both directions** (`Q2E_SPI_FRAME_LEN`, `spi_frame.v`, `q2e.v`).
- **MOSI (Copper to FPGA):** byte 0 is the command. `0x00` polls; `0x01`-`0x1E` carry that many
  keystroke bytes; the rest are in the command table below.
- **MISO (FPGA to Copper):** byte 0 is the magic `0xA2`; the rest is telemetry, re-pointed by
  some commands (capture, DDR read, debugger trace). A frame without `0xA2` means "no FPGA".

**Telemetry frame (MISO)** (`q2e_protocol.vh`):

| Byte | Field |
|---|---|
| 0 | magic `0xA2` |
| 1 | status: keyboard strobe, any-key-down, RESB, PHI2 |
| 2 | last key |
| 3 | video mode bits |
| 4 | disk head |
| 5 | disk/ProDOS flags; bit 2 = the image has the splash framebuffer, bit 1 = developer image |
| 6-9 | floppy and HD block indices |
| 10 | system flags (DDR3 ready, vcfg present, vcfg echo) |
| 11-12 | disk debug |
| 13 | capture/debug flags |
| 14 | capture ack |
| 15 | capture debug value |
| 16-47 | capture window (32 bytes), or the debugger window, or a DDR read. The debugger window does not exist in the release `q2e` image (decision 38) |
| 48-50 | DDR3 diagnostics |
| 51-53 | CPU memory-port state |
| 54-63 | RTC write sequence and 8 BCD time bytes |

**Commands (MOSI byte 0):**

| Opcode | Name | Payload / use |
|---|---|---|
| `0x00` | poll | no payload |
| `0x01`-`0x1E` | key bytes | opcode = count; `0xFE`/`0xFF` lead special packets |
| `0x20` | disk control | slot 7 presence/sizes, read status |
| `0x25` | RTC sync | hundredths, sec, min, hr, dow, day, mon, yr, last seq |
| `0x30` | WOZ chunk | floppy image bytes into DDR3 Region 1 |
| `0x38` | HD chunk | 512-byte block into DDR3 Region 4. Flags (b6): `0x01` last, `0x02` error, `0x04` framebuffer: the words go to the splash framebuffer in Region 3 instead, word `{blk, offset}` |
| `0x39` | DDR read | 16 words of a disk into the telemetry window |
| `0x40` | VRAM capture | 32-byte RAM readback, main or aux |
| `0x41` | splash data | boot-splash RAM write |
| `0x42` | splash mode | display mode override |
| `0x43` | video cfg | byte 1 = `{3'b0, scanl[1:0], vmode[2:0]}` |
| `0x44` | framebuffer | b1 bit 0: show the 720 x 480 splash framebuffer; taken only while the CPU is held, cleared when it runs |
| `0x45` | system run | b1 bit 0: 1 = release the CPU (a cold start), 0 = hold it |
| `0x46` | palette | b1 first index, b2 count (up to 20), then r, g, b per entry |
| `0x47` | ROM staging | Dynamic ROM staging into FPGA DPRAMs: b1 = rom_id (0=Sys, 1=Char, 2=Disk2, 3=SSC, 4=Mouse), b2/b3 = addr LO/HI, b4 = count (1..56), b5.. = data |
| `0x48` | audio cfg | b1 bit 0 drive sound, bit 1 analog audio, bit 2 HDMI audio |
| `0x49` | CPU speed | b1 bits 1..0 = rate (`0` 1.023 MHz, `1` 3.58 MHz, `2` 7.16 MHz), bit 2 = hold 1.023 MHz while the Disk II motor runs. Taken at a cycle boundary; the rate is echoed in telemetry byte 1 bits 1..0, the slow flag in bit 2, and bit 3 says the image has this register |
| `0x4A` | RamWorks cfg | b1 bits 2..0 = RamWorks III memory size (`0` 64 KB, `1` 256 KB, `2` 512 KB, `3` 1 MB, `4` 4 MB, `5` 8 MB, `6` 16 MB default). Masks `$C071/$C073/$C075/$C077` bank writes to the selected bank count; not cleared by RESB |
| `0x50`-`0x58` | debugger | halt, cont, step, breakpoints, peek/poke, trace, regs |
| `0x60` | SSC bytes | b1 = count (1..28), b2..b29 into the card's receive FIFO |
| `0x61` | SSC read | answer in the window: count, status, command, control, then up to 28 transmit bytes |
| `0x62` | SSC lines | b1 = modem status lines: bit 0 DCD, bit 1 DSR |
| `0xFE` | key packet | `0xFE, ascii & 0x7F, buttons & 0x07` inside keystroke stream |
| `0xFF` | special packet | `0x01` gamepad (`buttons, pdl0, pdl1`), `0x03` reset, `0x04` keys up, `0x05` mouse (`buttons, dx, dy`) |

The Super Serial Card also uses telemetry byte 13 bits 2..0: `0x01` card present, `0x02` transmit data waiting, `0x04` attention (command/control written since the last `0x61`).

There is no CRC field and no sequence number on the wire; the magic byte, the fixed frame
length and the IRQ handshake are the integrity mechanism.

**Bench results (2026-10-31, PRD 15.4):** 4 KB transfers are error-free at 28.6 MHz (2.68 MB/s
each way, full duplex); 57.3 MHz fails on MISO. DMA lengths of 16 and 4096 bytes work on the S3.

---

## 12.3 Carbon Wing Serial Link

A UART link, 1 Mbaud, 8N1, 3.3 V, on `J_EXP_BUS` pins B33 (`WING_TX`, FPGA to Wing) and B34 (`WING_RX`, Wing to FPGA); SO-DIMM pins 121 and 123 (4.1.3). Frames are sent every 1 ms and at once on a change. A frame is valid only if its sync byte and `crc8` (polynomial `0x07`, over the bytes between sync and crc) match; a receiver resynchronises on the next sync byte. This is a first proposal (open item O9).

**FPGA to Wing (11 bytes)**

| Byte | Name | Meaning |
|---|---|---|
| 0 | `sync` | `0xA5` |
| 1 | `flags` | bit 0 keyboard section enabled, bit 1 game section enabled, bit 2 input capture (hold Wing keys and report them; the OSD it was specified for is a non-goal, 19.2 item 10), bit 3 clear the strobe latch |
| 2 | `axis_src` | bits 0-3, axis 0-3: `1` use the gamepad value below, `0` use the analog port |
| 3 | `inj_key` | 7-bit ASCII key from the ESP32, `0` = none |
| 4 | `inj_seq` | increments for each injected key |
| 5 | `inj_pb` | bits 0-2: ESP32 PB0-PB2 |
| 6-9 | `axis0..axis3` | gamepad axis values, 0-255 |
| 10 | `crc8` | |

**Wing to FPGA (8 bytes)**

| Byte | Name | Meaning |
|---|---|---|
| 0 | `sync` | `0x5A` |
| 1 | `id` | high nibble `0x1` = Carbon Wing, low nibble = version |
| 2 | `status` | bit 0 keyboard latch full, bit 1 any key down, bit 2 Ctrl-Reset active, bit 3 game section present, bit 4 key table valid |
| 3 | `mods` | bit 0 Shift, bit 1 Ctrl, bit 2 Caps Lock, bit 3 Open Apple, bit 4 Solid Apple |
| 4 | `key` | newest Wing key (ASCII), `0` = none |
| 5 | `key_seq` | increments for each new key |
| 6 | `pb` | bits 0-2: port buttons |
| 7 | `crc8` | |

**Rules.** No Wing frame for 15 ms means the Wing is absent. While input capture is set the Wing does not queue its keys into the Apple latch; the FPGA forwards each new `key` (by `key_seq`) to Copper as `OP_KEY_EVENT`. The delay from a change to the CPU seeing it is at most about 1.2 ms (frame period plus transfer); Milestone 13 measures it.
