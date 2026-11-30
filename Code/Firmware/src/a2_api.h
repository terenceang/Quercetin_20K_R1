/*
 * a2_api.h - The board's API, independent of how a request got here.
 *
 * Handlers read a request and fill a response.  HTTP (a2_web_input.c) and USB (fpga_serial.c)
 * are thin adapters over this table, so a feature added here exists on both.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "a2_screencap.h"

typedef struct {
    const char *query; /* without the '?', or NULL */
    const char *body;  /* NUL terminated, or NULL */
} a2_api_req_t;

typedef struct {
    int status;
    const char *type;
    const uint8_t *data;
    size_t len;
    const char *hdr[2][2]; /* name, value; name NULL if unused */

    /* storage for the above */
    char text[1024];
    char path[192];
    a2_screencap_t cap;
    bool has_cap;
    char *heap;      /* freed with the response */
    size_t heap_len;
    bool restart;    /* restart once the answer is sent, in a2_api_free() */
} a2_api_resp_t;

typedef void (*a2_api_fn)(const a2_api_req_t *req, a2_api_resp_t *resp);

typedef struct {
    const char *method;
    const char *path;
    a2_api_fn fn;
} a2_api_route_t;

extern const a2_api_route_t a2_api_routes[]; /* ends with a NULL path */

/* A file name in /sdcard/Disks that can't leave the folder. */
bool a2_api_disk_name_ok(const char *name);
void a2_api_url_decode(char *s);

/* Run a request. 404 and 405 are answered here. Release with a2_api_free(). */
void a2_api_call(const char *method, const char *path, const a2_api_req_t *req, a2_api_resp_t *resp);
void a2_api_free(a2_api_resp_t *resp);
