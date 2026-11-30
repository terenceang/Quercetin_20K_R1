#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include "esp_err.h"

#define A2_ROM_SYS_SIZE     16384
#define A2_ROM_CHAR_SIZE     4096
#define A2_ROM_DISK2_SIZE     256
#define A2_ROM_SSC_SIZE      2048
#define A2_ROM_MOUSE_SIZE    2048
#define A2_ROM_TCLK_SIZE     2048
#define A2_ROM_DIAG_U11_SIZE 4096
#define A2_ROM_DIAG_U9_SIZE  8192
#define A2_ROM_GRAPPLER_SIZE 4096
#define A2_ROM_PCPI_SIZE     2048

#ifdef __cplusplus
extern "C" {
#endif

/**
 * Stage all modular ROMs into the FPGA over the high-speed SPI link.
 * Must be called while the 65C02 CPU is held in reset (during boot splash).
 */
esp_err_t a2_rom_stage_boot(void);

/* After a2_rom_stage_boot(): the ROMs the profile needs that were missing or failed
 * their CRC, one "DISK II BOOT ROM - BAD CRC" line each (a2_disk.c's error screen). */
int a2_rom_fail_count(void);
const char *a2_rom_fail_line(int i);
/* True when the CPU cannot run (system or diagnostic ROM bad): the boot keeps it held. */
bool a2_rom_fatal(void);

/**
 * Stage an arbitrary ROM buffer into the FPGA.
 * @param rom_id     Target ROM (Q2E_ROM_ID_SYS, Q2E_ROM_ID_CHAR, etc.)
 * @param base_addr  Offset within the target ROM (typically 0)
 * @param data       Pointer to binary ROM data
 * @param len        Number of bytes to stage
 */
esp_err_t a2_rom_stage_buffer(uint8_t rom_id, uint16_t base_addr, const uint8_t *data, size_t len);

/**
 * Returns true if the system ROM has been successfully staged into the FPGA.
 */
bool a2_rom_is_staged(void);

/**
 * Returns the name or path of the active system ROM set.
 */
const char *a2_rom_active_set(void);

#ifdef __cplusplus
}
#endif
