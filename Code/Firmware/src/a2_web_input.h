/*
 * a2_web_input.h - Apple //e Web & Console Keyboard Input Subsystem
 *
 * Implements the apple2e_TP20K input protocol across the 28.6 MHz SPI link
 * between ESP32-S3 (Copper) and the FPGA.
 */
#pragma once

#include <stdint.h>
#include <stdbool.h>
#include "esp_err.h"
#include "esp_http_server.h"
#include "q2e_protocol.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    bool     resb;        /* CPU reset state (1: running, 0: reset) */
    bool     phi2;        /* CPU clock active */
    bool     kbd_strobe;  /* Keyboard strobe active (bit 7 of $C000) */
    bool     akd;         /* Any-key-down status ($C010 bit 7) */
    uint8_t  last_key;    /* Current/last character in $C000 */
    uint8_t  video_mode;  /* Text/graphics mode status */
    bool     ddr_ready;   /* DDR3 calibration status */
    bool     tel_valid;   /* at least one telemetry frame with the magic byte seen */
    bool     vcfg_present;/* this FPGA image has the 0x43 video register */
    uint8_t  vcfg_echo;   /* the video setting the FPGA holds (q2e_video.h) */
    bool     acfg_present;/* this FPGA image has the 0x48 audio register */
    uint8_t  acfg_echo;   /* the audio setting the FPGA holds (Q2E_ACFG_*) */
    bool     spd_present; /* this FPGA image has the 0x49 CPU speed register */
    uint8_t  spd_echo;    /* Q2E_SPD_MASK rate | Q2E_SPD_SLOW_DISK, as the FPGA holds it */
    uint8_t  rw_bank;     /* RAMWorks bank selected through $C073 (low 4 bits from telemetry) */
    bool     ssc_present; /* this FPGA image has the slot 1 Super Serial Card */
    bool     ssc_tx;      /* the card holds bytes for the modem */
    bool     ssc_attn;    /* DTR/baud changed since the last 0x61 read */
    uint8_t  proto_rev;   /* 1 when the FPGA carries the pairing fields, else 0 */
    bool     image_developer; /* the FPGA holds q2e_developer (it has debug_ctrl) */
    bool     fb_present;      /* the FPGA has the 720 x 480 splash framebuffer */
} a2_status_t;

/**
 * @brief Initialize SPI link to FPGA and start Apple //e input bridge.
 */
esp_err_t a2_web_input_start(void);

/**
 * @brief Snapshot of the last SPI frame the FPGA sent, valid magic or not.
 *        Returns false before the first frame arrives (or out == NULL).
 *        Backs the console `frame` dump (fpga_serial.c).
 */
bool a2_last_frame_get(uint8_t out[Q2E_SPI_FRAME_LEN]);

/**
 * @brief Start the web server. Needs the network stack, so call it after wifi_ntp_run().
 */
esp_err_t a2_web_server_start(void);

/** Input source identity for merging PB0..PB2 across USB, Web UI, and REST API. */
typedef enum {
    A2_INPUT_SRC_USB = 0,
    A2_INPUT_SRC_WEB,
    A2_INPUT_SRC_API,
    A2_INPUT_SRC_COUNT,
} a2_input_src_t;

/**
 * @brief Send one Apple II keypress packet (0xFE <code> <buttons>).
 */
esp_err_t a2_send_key(uint8_t ascii, uint8_t buttons);
esp_err_t a2_send_key_from(a2_input_src_t src, uint8_t ascii, uint8_t buttons);

/**
 * @brief Send a raw command packet across SPI link (e.g. 0x20 control, 0x30 floppy chunk).
 */
esp_err_t a2_send_raw_packet(const uint8_t *data, size_t len);

#define Q2E_DDR_READ_BYTES 32
/* Disk data back from DDR3 (cmd 0x39); from the SPI task only. */
esp_err_t a2_spi_ddr_read(int drive, bool floppy, uint32_t word, uint8_t *dest32);
esp_err_t a2_spi_ddr_read_dirty_map(int drive, uint16_t word_off, uint8_t *dest32);
esp_err_t a2_spi_ddr_clear_dirty(int drive);
esp_err_t a2_spi_send_now(const uint8_t *data, size_t len);
void a2_spi_woz_tx_reset(void);
uint32_t a2_spi_woz_tx_failures(void);
void a2_spi_drain_queue(uint32_t timeout_ms);

/**
 * @brief Send all-keys-up event (0xFF 0x04).
 */
esp_err_t a2_send_keys_up(void);

/**
 * @brief Send Ctrl-Reset action (0xFF 0x03 <buttons>).
 */
esp_err_t a2_send_reset(bool down, uint8_t buttons);
esp_err_t a2_send_reset_from(a2_input_src_t src, bool down, uint8_t buttons);

/**
 * @brief Copper's boot handshake (Q2E_CMD_SYS_RUN): hold the CPU / release it.
 *
 * The FPGA keeps RESB low from configuration until a2_sys_run(), and clears
 * the //e's warm-start vector ($03F2-$03F4) before releasing it.  So a release
 * is a genuine cold start: the ROM rescans the slots and boots the mounted
 * disk, no matter what was running before.  The FPGA has an 18.7 s failsafe if
 * Copper never answers.
 */
esp_err_t a2_sys_hold(void);
esp_err_t a2_sys_run(void);

/**
 * @brief Cold start: hold through the FPGA handshake, then release.
 *
 * This is the one definition of the boot reset sequence (a2_disk_boot, the
 * boot presets, the console's `reset`/`coldreset` and the API).  It is not a
 * RESET key press: the //e's cold/warm decision is its $03F2-$03F4 test, and
 * the FPGA clears that vector while the CPU is held.
 */
esp_err_t a2_reset_cold(void);

/**
 * @brief Warm reset: Ctrl-Reset, the //e keeps its running program.
 */
esp_err_t a2_reset_warm(void);

/**
 * @brief The display mode name for a telemetry video_mode byte ("TEXT 80-COL").
 *
 * Shared by GET /api/screen and the console's `status` / `mode`, which each
 * used to carry their own copy of this decision table.
 */
const char *a2_video_mode_name(uint8_t vm);

/**
 * @brief The display width in pixels/columns for a telemetry video_mode byte.
 */
int a2_video_mode_width(uint8_t vm);

/**
 * @brief Send gamepad paddle & button state (0xFF 0x01 <buttons> <pdl0> <pdl1>).
 */
esp_err_t a2_send_gamepad(uint8_t buttons, uint8_t pdl0, uint8_t pdl1);
esp_err_t a2_send_gamepad_from(a2_input_src_t src, uint8_t buttons, uint8_t pdl0, uint8_t pdl1);

/**
 * @brief Send mouse delta movement & button state (0xFF 0x05 <buttons> <dx> <dy>).
 */
esp_err_t a2_send_mouse(uint8_t buttons, int8_t dx, int8_t dy);
esp_err_t a2_send_mouse_from(a2_input_src_t src, uint8_t buttons, int8_t dx, int8_t dy);

/**
 * @brief Type a null-terminated string, pacing each character.
 *
 * The string is queued and typed by a private task, so the caller (an HTTP route
 * on the server's single task) is not blocked for 60 ms a character.  Returns as
 * soon as it is queued; a key or reset sent afterwards waits for the typing to
 * finish, so the order they were sent in is preserved.
 */
esp_err_t a2_type_string(const char *str);

/** Longest string a2_type_string accepts, including the terminator. */
#define A2_TYPE_MAX 132

/** @brief Set the RamWorks III size the FPGA should hold (Q2E_RAM_*: 0=64KB..6=16MB). */
void a2_ram_set_wanted(uint8_t ram);

/** @brief The RamWorks III size last passed to a2_ram_set_wanted(). */
uint8_t a2_ram_wanted(void);

/**
 * @brief Query current telemetry returned from FPGA.
 */
void a2_get_status(a2_status_t *out);

/**
 * @brief Set the HDMI video setting the FPGA should hold (vcfg, q2e_video.h).
 * The SPI task sends it at once and again whenever the FPGA's echo differs (at
 * most once a second), so it survives any FPGA reload.  RAM only: not saved.
 */
void a2_video_set_wanted(uint8_t vcfg);

/** @brief The video setting last passed to a2_video_set_wanted() (0 = Off/Off). */
uint8_t a2_video_wanted(void);

/**
 * @brief Set the audio setting the SPI task keeps in sync with the FPGA (Q2E_ACFG_*).
 */
void a2_audio_set_wanted(uint8_t acfg);

/** @brief The audio setting last passed to a2_audio_set_wanted(). */
uint8_t a2_audio_wanted(void);

/**
 * @brief Set the CPU speed the SPI task keeps in sync with the FPGA (Q2E_SPD_*).
 * Bits 1..0 are the rate, bit 2 (Q2E_SPD_SLOW_DISK) holds 1.023 MHz while the
 * Disk II motor runs.  Sent at once and again whenever the FPGA's echo differs.
 */
void a2_speed_set_wanted(uint8_t spd);

/** @brief The CPU speed last passed to a2_speed_set_wanted(). */
uint8_t a2_speed_wanted(void);

/**
 * @brief Read a block of Apple //e memory (e.g. VRAM) from FPGA via Copper SPI.
 * @param addr 16-bit 65C02 address (e.g. 0x0400 for Text Page 1)
 * @param dest Output buffer for captured bytes
 * @param len  Number of bytes to read
 */
esp_err_t a2_read_vram(uint16_t addr, uint8_t *dest, size_t len);

/* The same from aux RAM, at about 30 bytes per ms: addr and each 32 bytes are 8-aligned. */
esp_err_t a2_read_aux(uint16_t addr, uint8_t *dest, size_t len);

/* False for a request from a web page somewhere other than the board or localhost. */
bool a2_origin_ok(httpd_req_t *req);

/** Origin and, when enabled, the API token (X-A2-Token or ?token=).  This is
 *  what an HTTP handler checks before it may touch the machine; the USB console
 *  is exempt because it needs the board plugged in. */
bool a2_request_ok(httpd_req_t *req);

/** The most recent deferred job: id, state (0 none, 1 queued or running, 2 done)
 *  and the status the handler returned.  Reported by /api/status so a client
 *  that asked for ?async=1 can see when the work finished. */
void a2_job_last(uint32_t *id, int *state, int *http_status);

/* An HTTP update (ROM, FPGA, OTA stages) holds the CPU: the reload watchdog waits. */
bool a2_update_busy(void);

#ifdef __cplusplus
}
#endif
