/*
 * copper_defaults.h - Copper's build-time defaults, defined once.
 *
 * These values were previously repeated as literals in main.c, a2_api.c,
 * fpga_serial.c and wifi_ntp.c, so changing one meant finding every copy.
 * Anything that is also a hardware fact (pins, partitions) lives in
 * boards_pins.h / partitions.csv instead; this header is only for the
 * firmware's own tuning constants.
 */
#pragma once

/* SoftAP fallback identity (also reported by GET /api/wifi and the console's
 * `wifi`; ESP-IDF's own default address for the AP is 192.168.4.1). */
#define COPPER_AP_SSID       "Apple2e-Q20K"
#define COPPER_AP_IP         "192.168.4.1"
#define COPPER_MDNS_HOSTNAME "quercetin"

/* The RTC stores local time; system time from SNTP is UTC.  RTC_TZ_HOURS is
 * used when the boot sequence and the API both fall back to a timezone.
 * Adjust to your location. */
#define COPPER_RTC_TZ_HOURS 8

/* Serial console baud rate (the FPGA_SRAM/FILE_* transfers raise it per
 * request and drop back to this). */
#define COPPER_CONSOLE_BAUD 115200

/* Build variant tag, set by platformio.ini (-DFW_VARIANT=...): "release" for
 * the release image, "developer" for the image with the hardware debugger.
 * Both otherwise report the same git describe string, which is how a wrong
 * image/firmware pair gets mistaken for a hardware fault on the bench. */
#ifndef FW_VARIANT
#define FW_VARIANT "release"
#endif
