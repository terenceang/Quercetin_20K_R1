/*
 * boards_pins.h - MCU pin map, from tools/pins.csv and PRD 13
 * ("Copper Firmware & Pin Map"). Signal names match the pin map; schematic
 * net names differ in a few places (see PRD 13).
 */
#pragma once

#include "driver/gpio.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Shared I2C bus (RTC and TUSB320; PRD 13) */
#define PIN_I2C_SDA         GPIO_NUM_1  /* external 4.7 kohm pull-up pair to +3V3_ESP */
#define PIN_I2C_SCL         GPIO_NUM_2

/* User interface */
#define PIN_STATUS_LED      GPIO_NUM_17 /* LED2 WS2812C DIN via R14/Q11, inverted (FR6.4) */
#define PIN_MENU_BTN        GPIO_NUM_16 /* input with pull-up, closes to GND */
#define PIN_CAPTURE_BTN     GPIO_NUM_15 /* input with pull-up, closes to GND */

/* microSD (SDMMC host, 1-bit mode, GPIO matrix; PRD 13) */
#define PIN_SD_CLK          GPIO_NUM_8  /* SD_CLK_E */
#define PIN_SD_CMD          GPIO_NUM_3  /* strapping pin (JTAG source): 10k CMD pull-up holds it high at reset */
#define PIN_SD_D0           GPIO_NUM_7  /* SD_DAT0 */
#define PIN_SD_CD           GPIO_NUM_4  /* card-detect switch input with pull-up; low = card inserted */

/* Power and supervision (PRD 2.2.3.5) */
#define PIN_FPGA_DONE       GPIO_NUM_40 /* input from the FPGA DONE pin (SO-DIMM 136) */
#define PIN_FPGA_RECONFIG_N GPIO_NUM_41 /* open-drain to the FPGA RECONFIG_N pin (SO-DIMM 96) */

/* SPI link and ready line to the FPGA (PRD 12.1) */
#define PIN_SPI_SCK         GPIO_NUM_10
#define PIN_SPI_MISO        GPIO_NUM_11
#define PIN_SPI_CS          GPIO_NUM_12
#define PIN_SPI_MOSI        GPIO_NUM_13
#define PIN_COPPER_IRQ      GPIO_NUM_21

/* FPGA JTAG through the U9 selector mux (JP1 on ESP; PRD 4.2) */
#define PIN_FPGA_TCK        GPIO_NUM_47
#define PIN_FPGA_TMS        GPIO_NUM_9
#define PIN_FPGA_TDI        GPIO_NUM_18
#define PIN_FPGA_TDO        GPIO_NUM_14
#define PIN_USB_HOST_EN     GPIO_NUM_39 /* TPS2051C enable for the port 2 USB host 5 V */
#define PIN_USB_HOST_FLT    GPIO_NUM_38 /* TPS2051C fault, open drain, active low */

/* Port 2 USB host load switch (TPS2051C U17).  Defined once in board_io.c:
 * these were static inline here, so each translation unit kept its own copy of
 * the cached state and /api/host could disagree with the console. */
void usb_host_power_set(bool enable);
bool usb_host_power_get(void);
bool usb_host_fault_get(void);

#ifdef __cplusplus
}
#endif
