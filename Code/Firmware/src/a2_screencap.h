/*
 * a2_screencap.h - The one screen capture engine.
 *
 * Grab the //e's video RAM, render it through the NTSC decode (video_generator.v's rules),
 * encode it (PNG, or BMP when PNG can't be built or comes out no smaller), then hand the same
 * bytes to any destination: the SD card, HTTP, or USB serial.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "esp_err.h"

typedef struct {
    uint8_t *data;       /* the encoded image */
    size_t   len;
    bool     png;        /* else BMP */
    bool     partial;    /* 80-column or double-res mode: aux RAM failed to read, main half only */
    uint8_t  video_mode; /* Q2E_TEL_VID_* when grabbed */
    bool     ddr_ready;
    uint8_t *text;       /* the 1 KB text page, for text dumps */
    uint8_t *aux_text;   /* its aux half, when the mode shows it */
} a2_screencap_t;

/* Grab, render and encode.  Release with a2_screencap_free(). */
esp_err_t a2_screencap_take(a2_screencap_t *c);

/* The same, with the HDMI Color TV filter applied when tv is set (video_generator.v's colour_tv rules). */
esp_err_t a2_screencap_take_ex(a2_screencap_t *c, bool tv);
void a2_screencap_free(a2_screencap_t *c);

static inline const char *a2_screencap_mime(const a2_screencap_t *c)
{
    return c->png ? "image/png" : "image/bmp";
}

#define A2_SCREEN_ROW 81

/* Apple //e RAM layout -- the one copy.  Text row 0..23 and hires line 0..191
 * map into the page's memory in the interleaved order the hardware scans; the
 * splash writer and the screen capturer both use these. */
static inline uint16_t a2_text_base(bool page2) { return page2 ? 0x0800 : 0x0400; }
static inline uint16_t a2_hgr_base(bool page2)  { return page2 ? 0x4000 : 0x2000; }

static inline uint16_t a2_text_row_offset(int row)
{
    return (uint16_t)((row & 7) * 128 + (row >= 16 ? 80 : row >= 8 ? 40 : 0));
}

static inline uint16_t a2_hgr_line_offset(int y)
{
    return (uint16_t)((y & 7) * 0x400 + ((y >> 3) & 7) * 0x80 + (y >> 6) * 40);
}

/* One row (0-23) of the text page as ASCII, 40 or 80 columns: out holds A2_SCREEN_ROW bytes. */
void a2_screencap_text_row(const a2_screencap_t *c, int row, char *out);

/* Destination: dir on the SD card (NULL: /sdcard/captures).  Writes a new file and latest.<ext>
 * with latest.txt; path_out (may be NULL) gets the new file's name. */
esp_err_t a2_screencap_save(const a2_screencap_t *c, const char *dir, char *path_out, size_t path_len);
