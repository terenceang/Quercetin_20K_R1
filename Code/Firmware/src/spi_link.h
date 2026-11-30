/*
 * spi_link - SPI link to FPGA, ESP32 side (PRD 12).
 */
#pragma once

/**
 * @brief Bring up the ESP32 end of the SPI link: COPPER_IRQ
 *        an output, low; SPI2 slave, mode 0, frames of up to len bytes, one
 *        buffer in flight, COPPER_IRQ high while it is queued (PRD 12.2).
 *        Keep exactly one transaction queued, or the FPGA stalls on IRQ.
 */
void spi_link_slave_init(int len);
