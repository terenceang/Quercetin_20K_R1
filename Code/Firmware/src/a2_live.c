/*
 * a2_live.c - see a2_live.h.
 */
#include "a2_live.h"

#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include "freertos/ringbuf.h"
#include "freertos/stream_buffer.h"
#include "freertos/task.h"
#include "esp_log.h"
#include "a2_web_input.h"
#include "q2e_protocol.h"

#define MAX_CLIENTS 13 /* httpd's max_open_sockets */

static RingbufHandle_t s_tx;     /* any task in, sender task out */
static StreamBufferHandle_t s_rx; /* httpd in, console task out */
static httpd_handle_t s_server;
static volatile bool s_anyone;

void a2_live_write(const void *data, size_t len)
{
    if (s_anyone) xRingbufferSend(s_tx, data, len, 0);
}

void a2_live_reply(const void *data, size_t len)
{
    if (s_anyone) xRingbufferSend(s_tx, data, len, pdMS_TO_TICKS(2000));
}

size_t a2_live_read(void *data, size_t len, TickType_t wait)
{
    if (!s_rx) {                    /* console task can run before a2_live_init() */
        if (wait) vTaskDelay(wait);
        return 0;
    }
    return xStreamBufferReceive(s_rx, data, len, wait);
}

void a2_status_line(char *out, size_t size)
{
    a2_status_t st = {0};
    a2_get_status(&st);
    snprintf(out, size, "VID:%c PLL:%d D:%02X%02X000%X\r\n", (st.video_mode & Q2E_TEL_VID_TEXT) ? 'T' : 'G',
             st.ddr_ready ? 1 : 0, st.video_mode, st.last_key,
             (st.kbd_strobe ? 8 : 0) | (st.akd ? 4 : 0) | (st.resb ? 2 : 0) | (st.phi2 ? 1 : 0));
}

static int log_hook(const char *fmt, va_list ap)
{
    if (s_anyone) {
        char line[200];
        va_list copy;
        va_copy(copy, ap);
        int n = vsnprintf(line, sizeof line, fmt, copy);
        va_end(copy);
        if (n >= (int)sizeof line) { /* keep the line ending, so the next line stays its own */
            n = sizeof line - 2;
            line[n - 1] = '\n';
        }
        if (n > 0 && line[n - 1] == '\n') { /* the UART driver does this on the USB side */
            line[n - 1] = '\r';
            line[n++] = '\n';
        }
        if (n > 0) a2_live_write(line, n);
    }
    return vprintf(fmt, ap);
}

/* httpd doesn't call the handler for the handshake, so a refusal has to go here. */
static esp_err_t live_origin(httpd_req_t *req)
{
    /* Origin and the API token: the console over Wi-Fi is the same authority as
     * the console over USB, so it needs the same credential. */
    return a2_request_ok(req) ? ESP_OK : ESP_FAIL;
}

static esp_err_t live_handler(httpd_req_t *req)
{
    if (req->method == HTTP_GET) return ESP_OK;
    uint8_t buf[300];
    httpd_ws_frame_t frame = { .payload = NULL };
    esp_err_t err = httpd_ws_recv_frame(req, &frame, 0);
    if (err != ESP_OK) return err;
    if (frame.len > sizeof buf) {
        httpd_ws_send_frame_async(s_server, httpd_req_to_sockfd(req),
                                  &(httpd_ws_frame_t){ .type = HTTPD_WS_TYPE_CLOSE });
        return ESP_FAIL;
    }
    frame.payload = buf;
    err = httpd_ws_recv_frame(req, &frame, sizeof buf);
    if (err != ESP_OK) return err;
    switch (frame.type) {
    case HTTPD_WS_TYPE_BINARY:
    case HTTPD_WS_TYPE_TEXT:
        if (s_rx) xStreamBufferSend(s_rx, buf, frame.len, pdMS_TO_TICKS(100));
        break;
    case HTTPD_WS_TYPE_PING: {
        /* Answer: a proxy that probes and gets nothing drops the session. */
        httpd_ws_frame_t pong = { .type = HTTPD_WS_TYPE_PONG, .payload = buf, .len = frame.len };
        httpd_ws_send_frame(req, &pong);
        break;
    }
    case HTTPD_WS_TYPE_CLOSE: {
        /* Echo the close so both ends agree the session is over. */
        httpd_ws_frame_t close = { .type = HTTPD_WS_TYPE_CLOSE };
        httpd_ws_send_frame(req, &close);
        break;
    }
    default:
        break;
    }
    return ESP_OK;
}

static void sender(void *arg)
{
    TickType_t last_status = 0;
    /* A client that refuses a frame sits the next few out.  Kept per socket (skip_fd), not
     * per list position, and counted down on every frame it misses: counting only on a
     * good send never ran (a skipped client is not sent to), so one refusal muted that
     * position for good and every browser that reconnected into it timed out again. */
    uint8_t skip[MAX_CLIENTS] = {0};
    int skip_fd[MAX_CLIENTS];
    for (int i = 0; i < MAX_CLIENTS; i++) skip_fd[i] = -1;
    for (;;) {
        size_t n = 0;
        void *data = xRingbufferReceiveUpTo(s_tx, &n, pdMS_TO_TICKS(100), 1024);

        size_t count = MAX_CLIENTS;
        int fds[MAX_CLIENTS];
        bool anyone = false;
        if (httpd_get_client_list(s_server, &count, fds) == ESP_OK) {
            for (size_t i = 0; i < count; i++) {
                if (httpd_ws_get_fd_info(s_server, fds[i]) != HTTPD_WS_CLIENT_WEBSOCKET) continue;
                anyone = true;
                if (skip_fd[i] != fds[i]) { skip_fd[i] = fds[i]; skip[i] = 0; }   /* a new socket here */
                if (!data) continue;
                if (skip[i]) { skip[i]--; continue; }
                httpd_ws_frame_t frame = { .type = HTTPD_WS_TYPE_BINARY, .payload = data, .len = n };
                /* From this task, not httpd's: a long upload or a Wi-Fi scan there must not silence the link.
                 * The result is checked so one stalled client cannot keep the loop blocked: it would
                 * otherwise freeze the stream for every other client. */
                if (httpd_ws_send_frame_async(s_server, fds[i], &frame) != ESP_OK) {
                    skip[i] = 5;
                    ESP_EARLY_LOGW("a2_live", "socket %d refused a frame: skipping 5", fds[i]);
                }
            }
        }
        s_anyone = anyone;
        if (data) vRingbufferReturnItem(s_tx, data);

        if (anyone && xTaskGetTickCount() - last_status >= pdMS_TO_TICKS(1000)) {
            char row[40];
            a2_status_line(row, sizeof row);
            a2_live_write(row, strlen(row));
            last_status = xTaskGetTickCount();
        }
    }
}

void a2_live_init(void)
{
    if (!s_tx) s_tx = xRingbufferCreate(16 * 1024, RINGBUF_TYPE_BYTEBUF);
    if (!s_rx) s_rx = xStreamBufferCreate(1024, 1);
    esp_log_set_vprintf(log_hook);
}

void a2_live_start(httpd_handle_t server)
{
    if (!s_tx || !s_rx) {
        ESP_LOGE("a2_live", "not initialised: /api/live stays off");
        return;
    }
    s_server = server;
    httpd_uri_t uri = { .uri = "/api/live", .method = HTTP_GET, .handler = live_handler, .is_websocket = true,
                       .ws_pre_handshake_cb = live_origin };
    if (httpd_register_uri_handler(server, &uri) != ESP_OK) {
        ESP_LOGE("a2_live", "could not register /api/live");
        return;
    }
    if (xTaskCreate(sender, "a2_live", 4096, NULL, 5, NULL) != pdPASS) {
        ESP_LOGE("a2_live", "could not start the sender task");
    }
}
