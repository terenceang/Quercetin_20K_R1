/*
 * sd_test - microSD bring-up test (SDMMC host, 1-bit mode), per PRD 13.
 *
 * Pins: CLK 8, CMD 3 (strapping pin: the 10k CMD pull-up holds it high at
 * reset), D0 7, CD 4 (card-detect switch with pull-up, low = inserted).
 * The socket carries external 10k pull-ups on CMD/D1/D2/D3; the internal
 * pull-up flag is a backup. Card is mounted at /sdcard and left mounted.
 */
#pragma once

#include <stdbool.h>
#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * @brief Detect the card, mount the FAT filesystem and verify a write/read
 *        round-trip. Logs everything; ESP_OK = full pass.
 */
esp_err_t sd_test_run(void);

/**
 * @brief True if /sdcard is currently mounted (J_SD1 mainboard microSD).
 */
bool sd_test_mounted(void);

#ifdef __cplusplus
}
#endif
