/*
 * printer.h - Virtual Centronics / Grappler+ printer capture for Quercetin //e
 */
#pragma once

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#define PRINTER_BUF_MAX (64 * 1024)

void printer_init(void);
void printer_put_bytes(const uint8_t *data, size_t len);
size_t printer_get_len(void);
size_t printer_copy(uint8_t *dst, size_t max_len);
void printer_clear(void);
char *printer_to_json(void);
