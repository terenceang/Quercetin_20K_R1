#include "copper_log.h"
#include <string.h>
#include <strings.h>
#include "esp_log.h"
#include "freertos/FreeRTOS.h"

static esp_log_level_t s_log_level = ESP_LOG_INFO;
static int s_silence_depth = 0;
static portMUX_TYPE s_log_mux = portMUX_INITIALIZER_UNLOCKED;

esp_log_level_t copper_get_log_level(void)
{
    portENTER_CRITICAL(&s_log_mux);
    esp_log_level_t lvl = s_log_level;
    portEXIT_CRITICAL(&s_log_mux);
    return lvl;
}

void copper_set_log_level(esp_log_level_t level)
{
    if (level > ESP_LOG_VERBOSE) level = ESP_LOG_VERBOSE;
    /* esp_log_level_set() is void and silently refuses anything above
     * CONFIG_LOG_MAXIMUM_LEVEL (DEBUG here).  Storing the refused level made
     * copper_get_log_level() lie, and the console "restored" a level that had
     * never been applied.  Clamp to what this build can actually set. */
#if CONFIG_LOG_MAXIMUM_LEVEL < 5
    if ((int)level > CONFIG_LOG_MAXIMUM_LEVEL) {
        ESP_LOGW("copper_log", "verbose logging is not compiled in (max %d): using %d",
                 CONFIG_LOG_MAXIMUM_LEVEL, CONFIG_LOG_MAXIMUM_LEVEL);
        level = (esp_log_level_t)CONFIG_LOG_MAXIMUM_LEVEL;
    }
#endif
    portENTER_CRITICAL(&s_log_mux);
    s_log_level = level;
    const bool silenced = (s_silence_depth > 0);
    portEXIT_CRITICAL(&s_log_mux);
    if (!silenced) esp_log_level_set("*", level);
}

void copper_log_silence_push(void)
{
    portENTER_CRITICAL(&s_log_mux);
    const bool first = (s_silence_depth++ == 0);
    portEXIT_CRITICAL(&s_log_mux);
    if (first) esp_log_level_set("*", ESP_LOG_NONE);
}

void copper_log_silence_pop(void)
{
    portENTER_CRITICAL(&s_log_mux);
    esp_log_level_t restore = s_log_level;
    bool unmute = false;
    if (s_silence_depth > 0 && --s_silence_depth == 0) {
        unmute = true;
    }
    portEXIT_CRITICAL(&s_log_mux);
    if (unmute) esp_log_level_set("*", restore);
}

const char *copper_log_level_to_name(esp_log_level_t level)
{
    switch (level) {
    case ESP_LOG_NONE:    return "none";
    case ESP_LOG_ERROR:   return "error";
    case ESP_LOG_WARN:    return "warn";
    case ESP_LOG_INFO:    return "info";
    case ESP_LOG_DEBUG:   return "debug";
    case ESP_LOG_VERBOSE: return "verbose";
    default:              return "unknown";
    }
}

bool copper_parse_log_level(const char *str, esp_log_level_t *out_level)
{
    if (!str || !out_level) return false;
    while (*str == ' ' || *str == '\t') str++;

    if (!strcasecmp(str, "none") || !strcmp(str, "0")) {
        *out_level = ESP_LOG_NONE;
        return true;
    }
    if (!strcasecmp(str, "error") || !strcasecmp(str, "err") || !strcmp(str, "1")) {
        *out_level = ESP_LOG_ERROR;
        return true;
    }
    if (!strcasecmp(str, "warn") || !strcasecmp(str, "warning") || !strcmp(str, "2")) {
        *out_level = ESP_LOG_WARN;
        return true;
    }
    if (!strcasecmp(str, "info") || !strcmp(str, "3")) {
        *out_level = ESP_LOG_INFO;
        return true;
    }
    if (!strcasecmp(str, "debug") || !strcasecmp(str, "dbg") || !strcasecmp(str, "on") || !strcmp(str, "4")) {
        *out_level = ESP_LOG_DEBUG;
        return true;
    }
    if (!strcasecmp(str, "verbose") || !strcasecmp(str, "verb") || !strcmp(str, "5")) {
        *out_level = ESP_LOG_VERBOSE;
        return true;
    }
    if (!strcasecmp(str, "off")) {
        *out_level = ESP_LOG_NONE;
        return true;
    }
    return false;
}

bool copper_apply_log_level(const char *str)
{
    esp_log_level_t level;
    if (!copper_parse_log_level(str, &level)) return false;
    copper_set_log_level(level);
    return true;
}
