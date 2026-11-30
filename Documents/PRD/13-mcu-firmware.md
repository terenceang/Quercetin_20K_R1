# 13. Copper Firmware & Pin Map

> Part of the Q2e PRD, see [index](00-index.md).

> **Implementation Status (2026-11-02):**
> Copper firmware is **IMPLEMENTED & VERIFIED** on physical Rev 1 hardware.
> - **Platform**: ESP-IDF 6.1.0 on `ESP32-S3-WROOM-1-N16R8` (16 MB Flash, 8 MB octal PSRAM).
> - **SDMMC Host**: 1-bit native host at 20 MHz (CLK 8, CMD 3, D0 7), mounting FATFS at `/sdcard`.
> - **28.6 MHz SPI Link**: DMA slave with 64-byte frame exchanges to Gowin GW2A-LV18 FPGA.
> - **Mass Storage Bridge**: On-demand ProDOS block streaming (`cmd 0x38`) servicing 512-byte sectors in <0.6 ms.
> - **Dynamic ROM Staging**: Before CPU release, stages System, Font, Disk II, SSC, and Mouse ROMs over SPI (`cmd 0x47`) into FPGA DPRAMs (`src/a2_rom.c`).
> - **Input Subsystem**: Keyboard, game paddles, resets, and mouse events streamed over SPI (`0xFF 0x05`).
> - **Web & REST Server**: Embedded HTTP/1.1 on port 80 serving gzipped React 19 single-page application (`include/web_assets.h`), with machine profile reporting (`/api/profile`) and security token gating.
> - **Hardware RTC**: I2C DS3231MZ synchronization with SNTP network time (UTC+8).
> - **Super Serial Card bridge**: the 6551 ACIA is polled over the SPI link and a Hayes AT + telnet modem (`src/ssc_modem.c`) paces bytes at the programmed baud (9600 default), with `GET/POST /api/ssc` and the console `modem` command.

---

**Decided:** the ESP32-S3-WROOM-1-**N16R8** module (16 MB quad flash, 8 MB octal PSRAM, LCSC `C2913202`), with the microSD card on the SDMMC host in **1-bit mode** on GPIO 3/7/8 (the S3 SDMMC host routes through the GPIO matrix, so any GPIO works at full speed). Module pin numbers and functions are from the Espressif ESP32-S3-WROOM-1 datasheet v1.8 (Table 3-1), which was downloaded and read. Facts that shape the map:
- **Exposed GPIOs:** IO0-IO21, IO35-IO42, IO43/IO44 (TXD0/RXD0) and IO45-IO48. **GPIO 26-34 are not brought out on the module.** On the N16R8, **IO35-IO37 (module pins 28-30) are wired to the octal PSRAM inside the module and must stay unconnected** (Espressif: octal PSRAM uses GPIO 33-37).
- **Strapping pins:** IO0 and IO46 (boot mode), IO45 (flash voltage), IO3 (JTAG source). They work as ordinary GPIOs after reset, but nothing may fight their reset levels.
- **ADC:** ADC1 is IO1-IO10, ADC2 is IO11-IO20. ADC2 cannot be used while Wi-Fi is on, so the supply-sense inputs are on ADC1.
- **microSD in 1-bit mode:** only CLK, CMD and D0 go to the ESP32. A forum measurement read 64 MB in about 50 s in 1-bit mode versus 40 s in 4-bit mode ([esp32.com thread](https://esp32.com/viewtopic.php?p=92675)), and the ESP32-to-FPGA SPI link (at most 5 MB/s) is the real limit, so 4-bit mode is not worth three more pins. On the socket, D1, D2 and D3 have 10 kΩ pull-ups to `+3V3_ESP` (`R87`, `R86`, `R9`), as Espressif requires even in 1-bit mode; D3 must be high at power-up.
- **Result:** 33 usable GPIOs (36 less the three PSRAM pins), and the map uses all 33: **no spare**. The GPIO assignment follows the board floorplan (antenna over the back edge): the microSD pins sit on the module's left and bottom edges (pins 4, 7, 12, 15, in the socket's CD/D0/CLK/CMD order) and head straight to the left-edge socket, the BOOT/EN buttons and Status NeoPixel sit just below the module, and the SPI and JTAG pins face the FPGA. GPIO 1 and 2 are assigned to the I2C bus (`I2C_SDA` and `I2C_SCL`), dedicated to the DS3231 RTC.

| Function | Signal | GPIO | Module pin | Notes |
|---|---|---|---|---|
| SPI link to the FPGA (slave, FSPI pins through the GPIO matrix) | `SPI_SCK` | 10 | 18 | up to 40 MHz |
| | `SPI_MISO` | 11 | 19 | |
| | `SPI_CS` | 12 | 20 | |
| | `SPI_MOSI` | 13 | 21 | |
| | `COPPER_IRQ` | 21 | 23 | output to the FPGA: ready/attention (12.2) |
| microSD (SDMMC, 1-bit, GPIO matrix) | `SD_CLK` | 8 | 12 | check the achievable clock |
| | `SD_CMD` | 3 | 15 | strapping pin (JTAG source): the 10 kΩ CMD pull-up holds it high at reset, the default |
| | `SD_D0` | 7 | 7 | |
| | `SD_CD` | 4 | 4 | card-detect switch, input with pull-up |
| Octal PSRAM (N16R8, internal) | — | 35, 36, 37 | 28, 29, 30 | **must stay unconnected** |
| I2C bus (RTC) | `I2C_SDA` | 1 | 39 | One pull-up pair (4.7 kΩ) to +3V3_ESP; supports the onboard DS3231MZ RTC `U_RTC` (addr 0x68, backup battery on PicoBlade 1.25 mm `J_RTC_BAT`, §3.3) |
| | `I2C_SCL` | 2 | 38 | |
| USB Host (Port 2, USB-C) | `USB_D-` | 19 | 13 | Native USB OTG host pins; HID + X-Input host stack in `usb_host.c` (decision 63) |
| | `USB_D+` | 20 | 14 | |
| UART0 / Port 1 USB-C (flashing & console) | `TXD0` | 43 | 37 | To on-board USB-UART bridge (CH340C) on Port 1 USB-C |
| | `RXD0` | 44 | 36 | |
| FPGA JTAG link for OTA (4.2) | `FPGA_TCK` | 47 | 24 | through the selector mux (`JP1` on `ESP`) |
| | `FPGA_TMS` | 9 | 17 | |
| | `FPGA_TDI` | 18 | 11 | |
| | `FPGA_TDO` | 14 | 22 | input |
| | `JTAG_BUF_EN` | 48 | 25 | **Rev1: not connected (reserved).** The JTAG source is chosen by the `JP1` selector, not by firmware |
| Power and supervision (2.2.3.5) | `USB_HOST_FLT` | 38 | 31 | Digital input: Port 2 USB host (TPS2051C) fault flag (`~{FLT}`, active-low open-drain, 10 kΩ pull-up to +3V3_ESP) |
| | `V5_SENSE` | 5 | 5 | Reserved / unconnected on Rev 1 |
| | `WING_INT_N` | 6 | 6 | Wing interrupt input (J_EXP_BUS B32): open-drain wired-OR, active low, internal pull-up. A falling edge makes Copper send `OP_WING_SCAN` (PRD 5.2.8, 12.3) |
| | `USB_HOST_EN` | 39 | 32 | enables the USB host 5 V switch (its overcurrent flag `USB_HOST_FLT` is monitored on GPIO 38) |
| | `FPGA_DONE` | 40 | 33 | input from the FPGA's `DONE` pin (SO-DIMM 136) |
| | `FPGA_RECONFIG_N` | 41 | 34 | open-drain to the FPGA's `RECONFIG_N` pin (SO-DIMM 96) |
| | `MENU_BTN` | 16 | 9 | input with pull-up, button to ground: setup/self-test button; a power-up hold is logged only in Rev 1, it does not stop the boot (FR6.5, 4.2) |
| | `TUSB_INT` | 42 | 35 | Reserved / unconnected on Rev 1 |
| User interface | `BOOT` button | 0 | 27 | strapping: low at reset enters the USB bootloader |
| | `NC` | 46 | 16 | GPIO46 strapping pin (no connect) |
| | `STATUS_LED` | 17 | 10 | Status NeoPixel LED2 DIN via R14 (2.2 kΩ) and NPN Q11, inverted (FR6.4) |
| | `CAPTURE_BTN` | 15 | 8 | input with pull-up, button to ground: configured but not polled in Rev 1 (FR6.5) |
| Power switch | `MAIN_EN` | 45 | 26 | Reserved / unconnected on Rev 1 (strapping pin; leave floating input) |

Schematic net names differ from the signal names in the table in a few places: `SD_D0` and `SD_D3` are `SD_DAT0` and `SD_DAT3`, `FPGA_TCK`, `FPGA_TMS`, `FPGA_TDI` and `FPGA_TDO` are `ESP_TCK`, `ESP_TMS`, `ESP_TDI` and `ESP_TDO`, and `TXD0` and `RXD0` are `ESP_TXD0` and `ESP_RXD0`. The GPIO and module pin numbers are the same.

Notes:
- Moving TUSB320 to I2C freed pins for `USB_HOST_FLT` and `TUSB_INT` (now GPIO 38 and 42 on the module's right edge), providing full hardware protection on Port 2 and dynamic Type-C interrupt handling.
- 1-bit SD and the shared I2C bus free enough pins to fit the octal PSRAM's three reserved GPIOs and still carry every rev1 and rev2 signal.
- GPIO 39-42 are the ESP32's default JTAG pads; they carry other signals here. The ESP32's built-in USB-Serial-JTAG (GPIO 19/20) is dedicated to the Port 2 USB host port (for USB HID keyboard and gamepad), so rev1 has no ESP32 hardware debugger: firmware is flashed and logged over the CH340C UART on USB-C (with DTR/RTS auto-reset, or the BOOT/EN buttons), and updated in the field by OTA (FR5.8). A hardware debug JTAG header would need GPIO 39-42 back, or GPIO 19/20 brought to a USB connector.
- **PSRAM pin constraint:** the N16R8 connects GPIO 35, 36 and 37 to its octal PSRAM (WROOM-1 datasheet v1.8, Table 3-1 note b). This map keeps the SD card off those pins, so the firmware must set the SD pins explicitly (CLK 8, CMD 3, D0 7).

**ESP32 flash plan (16 MB, configured in [`Code/Firmware/partitions.csv`](../../Code/Firmware/partitions.csv)):**

| Partition | Type / SubType | Offset | Size | Purpose |
|---|---|---|---|---|
| Bootloader | bootloader | 0x0 | ~36 KB | First stage bootloader |
| Partition table | partlabel | 0x8000 | 4 KB | Partition map (MD5 verified) |
| `nvs` | data / nvs | 0x9000 | 24 KB (`0x6000`) | Wi-Fi credentials, paired BLE devices, NVS config |
| `otadata` | data / ota | 0xf000 | 8 KB (`0x2000`) | Active OTA slot selector |
| `app0` | app / ota_0 | 0x20000 | 4 MB (`0x400000`) | Application slot A (OTA firmware) |
| `app1` | app / ota_1 | 0x420000 | 4 MB (`0x400000`) | Application slot B (OTA firmware) |
| `storage` | data / spiffs | 0x820000 | 7.875 MB (`0x7e0000`) | SPIFFS, mounted at `/spiffs`: staged ROMs (`/spiffs/roms/*.rom`, decision 58), custom boot splash (decision 40), and future local assets |

The FPGA bitstream (about 1.8 MB) lives on the SD card in `/fpga` and in the FPGA module's own 4 MB flash (4.2.5), so the ESP32 flash has no bitstream partition.
