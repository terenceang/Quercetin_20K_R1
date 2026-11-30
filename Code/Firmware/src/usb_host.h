/*
 * usb_host.h - Native ESP32-S3 USB OTG Host (Port 2 J11) HID bridge.
 *
 * Supports USB HID keyboards, mice, and generic gamepads/joysticks,
 * translating their events into Apple //e SPI input packets.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    bool     initialized;
    uint8_t  keyboards;
    uint8_t  mice;
    uint8_t  gamepads;
    uint8_t  pdl0;
    uint8_t  pdl1;
    uint8_t  buttons;
    uint32_t kbd_reports;
    uint32_t kbd_nz;
    uint8_t  kbd_last_kc;
} q2e_usb_host_status_t;

/**
 * @brief Install the USB Host library and HID Host driver, and start
 *        handling Port 2 (J11) HID devices.
 */
esp_err_t q2e_usb_host_start(void);

/**
 * @brief Get a snapshot of the USB Host driver state and connected HID counts.
 */
void q2e_usb_host_get_status(q2e_usb_host_status_t *out);

#ifdef __cplusplus
}
#endif
