/*
 * a2_live.h - The console over a WebSocket (/api/live).
 *
 * The same bytes as the USB console, both ways: input packets and command lines in, logs and
 * command replies out.  So the page has one parser and one send(), whichever link is up.
 * Once a second it also carries the status line, which tells the page the board is alive.
 */
#pragma once

#include <stddef.h>
#include "freertos/FreeRTOS.h"
#include "esp_http_server.h"

void a2_live_init(void);                  /* before anything calls a2_live_write/read */
void a2_live_start(httpd_handle_t server); /* registers the route and starts sending */

/* Drops the bytes when the channel is backed up or nobody is connected. */
void a2_live_write(const void *data, size_t len);
/* The same for a command's answer, from the console task: waits for room, so a long one arrives whole. */
void a2_live_reply(const void *data, size_t len);

/* What the clients sent, for the console task. */
size_t a2_live_read(void *data, size_t len, TickType_t wait);

/* "VID:T PLL:1 D:<8 hex>\r\n": the video switches, $C000, strobe, any-key-down, RESB and PHI2. */
void a2_status_line(char *out, size_t size);
