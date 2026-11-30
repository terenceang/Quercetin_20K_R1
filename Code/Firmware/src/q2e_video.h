/*
 * q2e_video.h - names for the HDMI video setting (SPI command 0x43).
 *
 * vcfg = {3'b0, scanl[1:0], vmode[2:0]} (q2e_protocol.h).  One table for the
 * console and the web API, so both accept and print the same words.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include "q2e_protocol.h"

#define Q2E_VCFG(vmode, scanl) ((uint8_t)(((vmode) & Q2E_VCFG_VMODE_MASK) | \
                                           (((scanl) << Q2E_VCFG_SCANL_SHIFT) & Q2E_VCFG_SCANL_MASK)))
#define Q2E_VCFG_VMODE(v)      ((uint8_t)((v) & Q2E_VCFG_VMODE_MASK))
#define Q2E_VCFG_SCANL(v)      ((uint8_t)(((v) & Q2E_VCFG_SCANL_MASK) >> Q2E_VCFG_SCANL_SHIFT))

static const char *const q2e_vmode_names[] = { "off", "color_tv", "green", "amber", "white" };
#define Q2E_VMODE_COUNT 5

/** The API/console name of a vmode; 5..7 decode as Off in the FPGA, so they read "off". */
static inline const char *q2e_vmode_name(uint8_t vmode)
{
    return vmode < Q2E_VMODE_COUNT ? q2e_vmode_names[vmode] : q2e_vmode_names[Q2E_VMODE_OFF];
}

static inline bool q2e_vmode_parse(const char *s, uint8_t *vmode)
{
    for (uint8_t i = 0; i < Q2E_VMODE_COUNT; i++)
        if (strcmp(s, q2e_vmode_names[i]) == 0) { *vmode = i; return true; }
    return false;
}

static inline int q2e_scanl_percent(uint8_t scanl)
{
    return (scanl & 3) * 25;
}

static inline bool q2e_scanl_parse(int pct, uint8_t *scanl)
{
    if (pct != 0 && pct != 25 && pct != 50 && pct != 75) return false;
    *scanl = (uint8_t)(pct / 25);
    return true;
}
