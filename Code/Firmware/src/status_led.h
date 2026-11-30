/*
 * status_led - Status NeoPixel LED2 (WS2812C-2427) on GPIO 17, per PRD FR6.4.
 *
 * Signal path: GPIO17 -> R14 (2.2 kohm) -> Q11 (MMBT3904, inverting NPN) ->
 * LED2 DIN, with R85 (1 kohm) pulling DIN up to +5V_MAIN. The RMT stream is
 * emitted inverted on the pad and idles at the pre-invert low level, so DIN
 * idles low between frames as the WS2812 protocol requires.
 *
 * The FR6.4 colour/pattern table is serviced by a background task; states and
 * their priority order (update > FPGA error > fault > normal) match the PRD.
 * Brightness is kept at 10-15 % (16-32 of 255); white is never used.
 */
#pragma once

#include <stdint.h>
#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

/* FR6.4 status states (subset implemented so far). */
typedef enum {
    LED_STATE_BOOT = 0,   /* Blue, steady dim: firmware starting (FR6.4) */
    LED_STATE_LOADING,    /* Amber, slow blink 1 Hz: main rail on, CPU held in reset */
    LED_STATE_READY,      /* Green, steady dim: system up, machine running */
    LED_STATE_FAULT,      /* Red, steady: a fault is shown on the HDMI OSD */
    LED_STATE_FPGA_ERR,   /* Red, fast blink 4 Hz: FPGA not configured (DONE low) */
    LED_STATE_UPDATE,     /* Magenta, fast blink 4 Hz: firmware/SD copy in progress */
    LED_STATE_WIFI_JOINING, /* Cyan, breathing: joining Wi-Fi in station mode */
} status_led_state_t;

/**
 * @brief Set up the RMT TX channel and WS2812 encoder.
 */
esp_err_t status_led_init(void);

/**
 * @brief Push one raw RGB frame to the NeoPixel (blocking until sent).
 *        Used by the power-on self-test; normal firmware uses set_state().
 *
 * @param r red   [0..255]
 * @param g green [0..255]
 * @param b blue  [0..255]
 */
esp_err_t status_led_set_rgb(uint8_t r, uint8_t g, uint8_t b);

/**
 * @brief Start the background pattern task (FR6.4 colours and blink codes).
 */
void status_led_start(void);

/**
 * @brief Select the displayed FR6.4 state. Takes effect within one 50 ms tick.
 *
 * FR6.4 priority (update > FPGA error > fault > normal states) is the
 * caller's responsibility for now; the boot flow is linear.
 */
void status_led_set_state(status_led_state_t state);

/**
 * @brief Current FR6.4 state (for the console heartbeat).
 */
status_led_state_t status_led_get_state(void);

#ifdef __cplusplus
}
#endif
