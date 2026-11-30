/*
 * fpga_jtag - bit-banged JTAG to the FPGA through mux U9 (PRD 4.2).
 *
 * Reaches the FPGA only with JP1 on ESP (shunt 1-2); with JP1 on the cable
 * side U9 disconnects these pins and the read returns all 1s or 0s.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

#define FPGA_JTAG_IDCODE_GW2A18 0x0000081Bu

/**
 * @brief Read the FPGA's IDCODE, then leave every JTAG pin as a plain input.
 *        ESP_OK only when it reads the GW2A-18 ID.
 */
esp_err_t fpga_jtag_read_idcode(uint32_t *idcode);

/**
 * @brief Non-destructively read the FPGA's 32-bit USERCODE (bitstream checksum/ID).
 */
esp_err_t fpga_jtag_read_usercode(uint32_t *usercode);

/**
 * @brief Non-destructively read the SOM SPI NOR flash 3-byte JEDEC ID (0x9F)
 *        and 8-byte (64-bit) factory Unique ID (0x4B) via JTAG SPI passthrough.
 *        Does not erase SRAM. Returns ESP_OK if the flash responds with a valid JEDEC ID.
 */
esp_err_t fpga_jtag_read_flash_uid(uint8_t jedec[3], uint8_t uid[8]);

/**
 * @brief Load a Gowin .fs bitstream file (e.g. on the SD card) into the FPGA
 *        SRAM, packed into PSRAM first. Volatile: power-off or RECONFIG_N
 *        brings back the flash image. ESP_OK when the status register shows
 *        DONE_FINAL and no CRC error. Every load and flash write refuses a
 *        bitstream that is not for the GW2A-18 (ESP_ERR_INVALID_ARG), and
 *        all JTAG calls are serialised (safe from any task).
 */
esp_err_t fpga_jtag_load_sram_fs(const char *path);

/**
 * @brief Same, from a packed buffer: the .fs bits MSB first (8 per byte),
 *        sum = the .fs header CheckSum. Used by the serial loader.
 */
esp_err_t fpga_jtag_load_sram_bin(const uint8_t *bits, size_t len, uint32_t sum);

/* Write a packed bitstream (as fpga_jtag_load_sram_bin) into the SOM's
 * config flash through the FPGA (erase, program, verify), then reboot the
 * FPGA from it. Persistent. JP1 on 1-2. */
esp_err_t fpga_jtag_write_flash_bin(const uint8_t *bits, size_t len);

#ifdef __cplusplus
}
#endif
