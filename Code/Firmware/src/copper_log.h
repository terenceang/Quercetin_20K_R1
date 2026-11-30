#pragma once

#include <stdbool.h>
#include "esp_log.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Get the current global log level configured on Copper */
esp_log_level_t copper_get_log_level(void);

/* Set the global log level on Copper */
void copper_set_log_level(esp_log_level_t level);

/* Convert a log level enum to human-readable string */
const char *copper_log_level_to_name(esp_log_level_t level);

/* Parse a string (e.g. "debug", "info", "warn", "error", "none", "0"-"5") into log level */
bool copper_parse_log_level(const char *str, esp_log_level_t *out_level);

/* Parse and apply in one step: the console's `debug` and POST /api/system/debug.
 * Returns false (and changes nothing) for a level it does not know. */
bool copper_apply_log_level(const char *str);

#ifdef __cplusplus
}
#endif
