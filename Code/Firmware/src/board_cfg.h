/*
 * board_cfg.h - board settings that outlive a power cycle.
 *
 * One owner for the settings the FPGA holds: the HDMI video byte (SPI
 * command 0x43, q2e_video.h) lives in NVS namespace "board", key "vcfg".
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"

/** Initialise NVS (if needed), load the saved video byte and hand it to the SPI task. */
esp_err_t board_cfg_init(void);

/** The video byte the board holds (vcfg, q2e_video.h). */
uint8_t board_cfg_vcfg(void);

/** Save and apply a video byte; an out-of-range value falls back to Off/Off. */
esp_err_t board_cfg_set_vcfg(uint8_t vcfg);

/** The audio byte the board holds (bit 0 = drive_sound, bit 1 = analog_audio). */
uint8_t board_cfg_acfg(void);

/** Save and apply an audio byte (masked to bits 1..0). */
esp_err_t board_cfg_set_acfg(uint8_t acfg);

/** The CPU speed byte the board holds (Q2E_SPD_MASK rate | Q2E_SPD_SLOW_DISK). */
uint8_t board_cfg_spd(void);

/** Save and apply a CPU speed byte; the default is 1.023 MHz with the disk auto-slow on. */
esp_err_t board_cfg_set_spd(uint8_t spd);

/** A rate's label: "1.023 MHz", "3.58 MHz", "7.16 MHz" ("" when out of range). */
const char *board_cfg_spd_name(uint8_t rate);

/** Parse "1", "1mhz", "3.58", "3.58mhz", "7.16", "7.16mhz", "off" -> a Q2E_SPD_* rate. */
bool board_cfg_spd_parse(const char *word, uint8_t *rate);

/** The RamWorks III memory size code (Q2E_RAM_64K..Q2E_RAM_16M). */
uint8_t board_cfg_ram(void);

/** Save and apply a RamWorks III size code (0=64KB..6=16MB). */
esp_err_t board_cfg_set_ram(uint8_t ram);

/** Label for a RamWorks III size code: "64KB", "256KB", "512KB", "1MB", "4MB", "8MB", "16MB". */
const char *board_cfg_ram_name(uint8_t ram);

/** Parse "64kb", "256kb", "512kb", "1mb", "4mb", "8mb", "16mb" (case-insensitive) -> Q2E_RAM_*. */
bool board_cfg_ram_parse(const char *word, uint8_t *ram);

/** The RTC's wall-clock offset from UTC, in whole hours (-12..+14). */
int8_t board_cfg_tz(void);

/** Save the RTC offset.  There is no DST rule: shift it twice a year. */
esp_err_t board_cfg_set_tz(int tz);

#define A2_TOKEN_LEN 4

/** The shared HTTP API token ("" before board_cfg_init()).  USB is exempt. */
const char *board_cfg_token(void);

/** True when HTTP requests must carry the token. */
bool board_cfg_auth_on(void);

/** Turn the token requirement on or off. */
esp_err_t board_cfg_set_auth(bool on);

/** True when token is A2_TOKEN_LEN alphanumeric characters (either case). */
bool board_cfg_token_valid(const char *token);

/** Set a custom token (must be A2_TOKEN_LEN alphanumeric characters). */
esp_err_t board_cfg_set_token(const char *token);

/** Replace the token with a fresh random one. */
esp_err_t board_cfg_rotate_token(void);

/** Boot splash preference stored in NVS (survives SD swaps). */
bool board_cfg_splash(void);
bool board_cfg_splash_stored(void);
esp_err_t board_cfg_set_splash(bool on);

/** Mark that a profile bundle was just flashed; the next boot resets machine
 *  settings & drives to the flashed profile's defaults and shows the 5s notice. */
esp_err_t board_cfg_mark_flashed(void);

/** True during the first boot after a flash (one-shot; cleared in board_cfg_init). */
bool board_cfg_just_flashed(void);

/** True if any runtime setting (video, speed, ramworks) differs from the active profile's defaults. */
bool board_cfg_has_overrides(void);

/** Reset machine settings (video, audio, speed, ramworks) back to active profile defaults. */
esp_err_t board_cfg_reset_to_profile(void);
