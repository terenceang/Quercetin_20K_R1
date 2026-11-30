/*
 * printer.c - Virtual Centronics / Grappler+ printer capture for Quercetin //e
 */

#include "printer.h"
#include "a2_live.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"

static const char *TAG = "printer";

static uint8_t *s_buf = NULL;
static size_t s_len = 0;
static SemaphoreHandle_t s_mux = NULL;
static portMUX_TYPE s_init_spin = portMUX_INITIALIZER_UNLOCKED;

void printer_init(void)
{
    if (s_mux && s_buf) return;
    SemaphoreHandle_t mux = NULL;
    uint8_t *buf = NULL;

    portENTER_CRITICAL(&s_init_spin);
    bool need_mux = (s_mux == NULL);
    bool need_buf = (s_buf == NULL);
    portEXIT_CRITICAL(&s_init_spin);

    if (need_mux) mux = xSemaphoreCreateMutex();
    if (need_buf) {
        buf = heap_caps_malloc(PRINTER_BUF_MAX, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
        if (!buf) buf = malloc(PRINTER_BUF_MAX);
        if (buf) memset(buf, 0, PRINTER_BUF_MAX);
    }

    portENTER_CRITICAL(&s_init_spin);
    if (!s_mux && mux) {
        s_mux = mux;
        mux = NULL;
    }
    if (!s_buf && buf) {
        s_buf = buf;
        s_len = 0;
        buf = NULL;
    }
    portEXIT_CRITICAL(&s_init_spin);

    if (mux) vSemaphoreDelete(mux);
    if (buf) free(buf);
    if (!s_buf) {
        ESP_LOGE(TAG, "failed to allocate printer buffer");
    }
}

void printer_put_bytes(const uint8_t *data, size_t len)
{
    if (!data || len == 0) return;
    printer_init();

    // 1. Live stream over WebSocket/console link: 0x1C <byte>
    uint8_t wire[64];
    size_t w_cnt = 0;
    for (size_t i = 0; i < len; i++) {
        wire[w_cnt++] = 0x1C;
        wire[w_cnt++] = data[i];
        if (w_cnt >= sizeof(wire)) {
            a2_live_write(wire, w_cnt);
            w_cnt = 0;
        }
    }
    if (w_cnt > 0) {
        a2_live_write(wire, w_cnt);
    }

    // 2. Append to circular/retained memory buffer
    if (!s_mux || !s_buf) return;
    if (xSemaphoreTake(s_mux, pdMS_TO_TICKS(100)) == pdTRUE) {
        for (size_t i = 0; i < len; i++) {
            if (s_len < PRINTER_BUF_MAX) {
                s_buf[s_len++] = data[i];
            } else {
                // Buffer full: shift left by 4KB to make room for continuing printout
                const size_t shift = 4096;
                memmove(s_buf, s_buf + shift, PRINTER_BUF_MAX - shift);
                s_len = PRINTER_BUF_MAX - shift;
                s_buf[s_len++] = data[i];
            }
        }
        xSemaphoreGive(s_mux);
    }
}

size_t printer_get_len(void)
{
    if (!s_mux) return 0;
    size_t len = 0;
    if (xSemaphoreTake(s_mux, pdMS_TO_TICKS(50)) == pdTRUE) {
        len = s_len;
        xSemaphoreGive(s_mux);
    }
    return len;
}

size_t printer_copy(uint8_t *dst, size_t max_len)
{
    if (!dst || max_len == 0 || !s_mux || !s_buf) return 0;
    size_t copied = 0;
    if (xSemaphoreTake(s_mux, pdMS_TO_TICKS(100)) == pdTRUE) {
        copied = s_len < max_len ? s_len : max_len;
        memcpy(dst, s_buf, copied);
        xSemaphoreGive(s_mux);
    }
    return copied;
}

void printer_clear(void)
{
    printer_init();
    if (!s_mux || !s_buf) return;
    if (xSemaphoreTake(s_mux, pdMS_TO_TICKS(100)) == pdTRUE) {
        s_len = 0;
        s_buf[0] = 0;
        xSemaphoreGive(s_mux);
    }
}

char *printer_to_json(void)
{
    printer_init();
    if (!s_mux || !s_buf) return strdup("{\"bytes\":0,\"text\":\"\"}");

    size_t cap = printer_get_len();
    if (cap == 0) return strdup("{\"bytes\":0,\"text\":\"\"}");

    uint8_t *copy = heap_caps_malloc(cap, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (!copy) copy = malloc(cap);
    if (!copy) return strdup("{\"bytes\":0,\"text\":\"\"}");

    size_t len = printer_copy(copy, cap);
    if (len == 0) {
        free(copy);
        return strdup("{\"bytes\":0,\"text\":\"\"}");
    }

    // Worst-case JSON escape: 6 chars per byte (\u00XX) + 64 bytes header/footer
    size_t est_size = (len * 6) + 64;
    char *json = heap_caps_malloc(est_size, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (!json) json = malloc(est_size);
    if (json) {
        size_t pos = snprintf(json, est_size, "{\"bytes\":%u,\"text\":\"", (unsigned)len);
        for (size_t i = 0; i < len && pos < est_size - 10; i++) {
            uint8_t c = copy[i];
            if (c == '"') {
                json[pos++] = '\\'; json[pos++] = '"';
            } else if (c == '\\') {
                json[pos++] = '\\'; json[pos++] = '\\';
            } else if (c == '\r') {
                json[pos++] = '\\'; json[pos++] = 'r';
            } else if (c == '\n') {
                json[pos++] = '\\'; json[pos++] = 'n';
            } else if (c == '\t') {
                json[pos++] = '\\'; json[pos++] = 't';
            } else if (c >= 0x20 && c <= 0x7E) {
                json[pos++] = (char)c;
            } else {
                pos += snprintf(&json[pos], est_size - pos, "\\u%04x", c);
            }
        }
        snprintf(&json[pos], est_size - pos, "\"}");
    }
    free(copy);
    return json ? json : strdup("{\"bytes\":0,\"text\":\"\"}");
}
