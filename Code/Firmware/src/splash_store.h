/* splash_store.h - the boot splash artwork, kept in SPIFFS.
 *
 * The artwork is 160 scanlines of 40 bytes in y order -- the layout
 * tools/gen_splash.py generates and a2_disk.c streams to the FPGA.  It lives at
 * /spiffs/splash.hgr so it can be replaced from the Web UI without a firmware
 * rebuild.  src/splash_hgr.h is only the built-in fallback and the reset target.
 */
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
    SPLASH_ART_W     = 40,
    SPLASH_ART_H     = 160,
    SPLASH_ART_BYTES = SPLASH_ART_W * SPLASH_ART_H,   /* 6400 */
};

/* Mount the "storage" partition at /spiffs (formatting it once if it is blank).
 * Idempotent: every caller may ask.  False means there is no usable storage, and
 * the built-in artwork is used. */
bool splash_store_init(void);

/* Is a custom artwork file present, and how big is it? */
bool   splash_store_present(void);
size_t splash_store_size(void);

/* Read exactly `len` bytes (normally SPLASH_ART_BYTES) of the custom artwork. */
bool splash_store_read(uint8_t *out, size_t len);

/* Replace the custom artwork.  `len` must be SPLASH_ART_BYTES.  Written to a
 * temporary file first, so a failed write leaves the old artwork alone. */
bool splash_store_write(const uint8_t *in, size_t len);

/* Delete the custom artwork: the next boot uses the built-in one. */
bool splash_store_clear(void);
