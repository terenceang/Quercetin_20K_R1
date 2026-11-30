/*
 * fpga_serial - load the FPGA SRAM from the PC over the USB serial console
 * (UART0, CH340C). PC side: Tools/fpga_sram_load.py; Documents/Guides/PROGRAMMING.md 5.5.
 */
#pragma once

/** @brief Start the task that listens for FPGA_SRAM commands on UART0. */
void fpga_serial_start(void);

/**
 * @brief True while a FPGA_SRAM/FPGA_FLASH transfer owns the FPGA.
 *
 * The boot watchdog (main.c, fpga_reload_watch) must stay out of the way: a
 * flash aborts the moment Copper restarts, and the CPU is legitimately "held"
 * for the whole transfer.
 */
bool fpga_serial_busy(void);
void fpga_serial_set_busy(bool busy);
