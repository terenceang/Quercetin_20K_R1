/*
 * selftest - Rev1 unattended boot self-test (Documents/Guides/SELFTEST.md). Needs the
 * selftest bitstream (Code/RTL/src/selftest.v) in the FPGA: results go to the
 * USB console and, over the SPI link, to the HDMI screen. Never returns.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>

void selftest_run(void);
bool selftest_fpga_status(uint32_t *good_frames, uint32_t *total_frames, uint8_t *status, int *fpga_done);
