/*
 * ssc_modem.h - the Copper half of the Super Serial Card (PRD 15.2, FR4.1/4.2).
 *
 * Silicon owns the 6551 registers and the card FIFOs; this side owns the line:
 * the Hayes AT interpreter, the telnet client, the DCD/DSR lines and the baud
 * pacing.  The SPI task moves bytes across the link and this module never
 * touches the link, so the two never contend for it.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

/** Start the modem task.  Safe to call before the SPI task exists: the rings
 *  are created here and the SPI side only ever touches them through the calls
 *  below.  Needs the lwIP stack for `ATDT`. */
void ssc_modem_start(void);

/* ---- SPI task -> modem (the card side) ------------------------------- */

/** A byte the Apple wrote to the 6551 data register (0x61's window). */
void ssc_modem_card_rx(uint8_t b);

/** The card's 6551 registers, as read by the 0x61 poll.  Called every poll,
 *  so the modem only reacts to a change of DTR or baud. */
void ssc_modem_card_regs(uint8_t status, uint8_t cmd, uint8_t ctrl);

/** Bytes the modem has paced and wants in the card's receive FIFO.  Copies at
 *  most `max` (up to Q2E_SSC_WIN_DATA_MAX) and returns the count. */
size_t ssc_modem_take_tx(uint8_t *buf, size_t max);

/** The card's DCD/DSR inputs now.  Returns true when either changed since the
 *  last call, so the SPI task can send 0x62 only on a change. */
bool ssc_modem_lines(uint8_t *bits);

/* ---- API / console ---------------------------------------------------- */

/** Type one line at the modem exactly as the Apple would (a CR is appended).
 *  In command mode it runs AT commands; in data mode it goes to the remote.
 *  The responses go to the Apple, which is where an AT terminal expects them. */
esp_err_t ssc_modem_type(const char *line);

/** Hang up an active call (even while online in data mode) or abort a dial. */
void ssc_modem_hangup(void);

/** JSON for GET /api/ssc (and the console `modem` command). */
void ssc_modem_status_json(char *out, size_t n);

#ifdef __cplusplus
}
#endif
