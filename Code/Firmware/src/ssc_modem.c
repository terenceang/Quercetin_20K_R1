/*
 * ssc_modem.c - the Copper half of the Super Serial Card (PRD 15.2).
 *
 * A Hayes-compatible modem on the far side of the 6551: the SPI task hands it
 * the bytes the Apple writes and takes back the bytes the Apple should read,
 * while this module runs the AT interpreter and a telnet client.  The model is
 * the same one Code/Web/src/modem.js documents for the browser-side modem, but
 * the transport is a real lwIP socket on the ESP32 instead of a WebSocket.
 *
 * One design rule shapes the code: bytes reach the card at the baud rate the
 * 6551 control register names, never faster.  A real UART would clock them out
 * one at a time; here a 10 ms credit accumulator does the same job, so the
 * Apple's polling software sees the pace it programmed and the card's receive
 * FIFO only ever absorbs a poll's worth of bytes.
 */
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "lwip/sockets.h"
#include "lwip/netdb.h"

#include "ssc_modem.h"
#include "q2e_protocol.h"

static const char *TAG = "ssc_modem";

#define SSC_TASK_STACK      6144
#define SSC_TASK_PRIO       4
#define SSC_TICK_MS         10

#define PENDING_SZ          8192
#define TO_CARD_SZ          1024
#define FROM_CARD_SZ        1024

/* 6551 control-register baud codes (PRD 15.2).  Code 0 is the 16x external
 * clock: 1.8432 MHz / 16 = 115200, which is what the old browser bridge used.
 * Codes 1-5 are the datasheet's slow rates -- 50/75/110/134.5/150 -- which used
 * to all answer 110, pacing the card up to 3x too fast for software that asks
 * for 50 baud. */
static const int s_baud_table[16] = {
    115200, 50, 75, 110, 135, 150, 300, 600,
    1200, 1800, 2400, 3600, 4800, 7200, 9600, 19200,
};

static const char *const s_words[9] = {
    "OK", "CONNECT", "RING", "NO CARRIER", "ERROR", NULL, "NO DIALTONE", "BUSY", "NO ANSWER",
};

/* Telnet: IAC sequences from the remote. */
#define TN_IAC  255
#define TN_DONT 254
#define TN_DO   253
#define TN_WONT 252
#define TN_WILL 251
#define TN_SB   250
#define TN_SE   240
#define TN_OPT_ECHO 1
#define TN_OPT_SGA  3

typedef struct {
    uint8_t *buf;
    size_t   cap;
    size_t   head, tail;
} ring_t;

static uint8_t *s_pending_mem;
static uint8_t s_to_card_mem[TO_CARD_SZ];
static uint8_t s_from_card_mem[FROM_CARD_SZ];
static ring_t s_pending   = { NULL,            PENDING_SZ,   0, 0 };
static ring_t s_to_card   = { s_to_card_mem,   TO_CARD_SZ,   0, 0 };
static ring_t s_from_card = { s_from_card_mem, FROM_CARD_SZ, 0, 0 };
static SemaphoreHandle_t s_ring_mux;

/* Shared with the SPI task (aligned words are atomic on the S3). */
static volatile uint8_t  s_card_status, s_card_cmd, s_card_ctrl;
static volatile int      s_card_baud = 9600;
static volatile bool     s_card_dtr;
static volatile bool     s_line_dcd, s_line_dsr = true;

/* Modem state, owned by the modem task. */
static bool s_echo = true, s_verbose = true, s_quiet = false;
static int  s_dcd_mode = 1, s_dtr_mode = 2;
static int  s_reg[32];
static char s_line[96];
static size_t s_line_len;
static char s_last[96];
static bool s_conn;            /* a connection exists, data mode or not */
static bool s_online;          /* data mode (modem.js "online") */
static int  s_sock = -1;
static char s_peer[96] = "";
static bool s_telnet;
static int  s_tn_state, s_tn_cmd;
static int  s_plus;
static int64_t s_last_rx, s_esc_at;
static int64_t s_credit_q;     /* bytes * 10000 */
static int64_t s_last_tick;
static bool s_lines_valid;
static uint8_t s_lines_last;

/* A dial runs in its own short task so DNS and the connect cannot stall the
 * modem: 0 idle, 1 the worker is out, 2 its answer is in s_dial_sock. */
static volatile int  s_dial_state;
static volatile int  s_dial_sock = -1;
static volatile bool s_dial_abort;
static volatile bool s_hangup_req;
static char s_dial_host[64];
static int  s_dial_port;

static void modem_task(void *arg);
static void hangup(bool with_result);

/* ------------------------------------------------------------------ rings */

static size_t ring_count(const ring_t *r)
{
    return (r->head + r->cap - r->tail) % r->cap;
}

static bool ring_push(ring_t *r, uint8_t b)
{
    const size_t n = (r->head + 1) % r->cap;
    if (n == r->tail) return false;
    r->buf[r->head] = b;
    r->head = n;
    return true;
}

static bool ring_pop(ring_t *r, uint8_t *b)
{
    if (r->head == r->tail) return false;
    *b = r->buf[r->tail];
    r->tail = (r->tail + 1) % r->cap;
    return true;
}

/* Every ring access is this short lock: no logging, no socket I/O inside. */
static bool lock_rings(void)
{
    return s_ring_mux && xSemaphoreTake(s_ring_mux, pdMS_TO_TICKS(20)) == pdTRUE;
}
static void unlock_rings(void)
{
    if (s_ring_mux) xSemaphoreGive(s_ring_mux);
}

static void pending_byte(uint8_t b)
{
    if (lock_rings()) {
        if (!ring_push(&s_pending, b)) ESP_LOGW(TAG, "output ring full: dropped a byte");
        unlock_rings();
    }
}

static void pending_bytes(const uint8_t *p, size_t n)
{
    if (lock_rings()) {
        for (size_t i = 0; i < n; i++) {
            if (!ring_push(&s_pending, p[i])) { ESP_LOGW(TAG, "output ring full"); break; }
        }
        unlock_rings();
    }
}

static void pending_str(const char *s)
{
    pending_bytes((const uint8_t *)s, strlen(s));
}

/* ------------------------------------------------------------ line state */

static void update_lines(void)
{
    const bool dcd = (s_dcd_mode == 0) || s_conn;
    if (dcd != s_line_dcd || !s_line_dsr) {
        s_line_dcd = dcd;
        s_line_dsr = true;
    }
}

static void result_extra(int code, const char *extra)
{
    if (s_quiet) return;
    char buf[96];
    if (s_verbose) snprintf(buf, sizeof buf, "\r\n%s%s\r\n", s_words[code] ? s_words[code] : "", extra ? extra : "");
    else           snprintf(buf, sizeof buf, "%d\r", code);
    pending_str(buf);
}

static void result(int code)
{
    result_extra(code, NULL);
}

static void echo_bytes(const char *s, size_t n)
{
    /* Command mode only (card_byte returns before this in data mode), so the
     * telnet peer's ECHO option has no say here. */
    if (s_echo) pending_bytes((const uint8_t *)s, n);
}

/* ------------------------------------------------------------- transport */

/* Telnet option replies are part of the command stream: their IAC is not
 * doubled (only a 0xFF in the user data is). */
static void remote_raw(const uint8_t *p, size_t n)
{
    if (s_sock >= 0) send(s_sock, p, n, 0);
}

static void remote_send(const uint8_t *p, size_t n)
{
    if (!s_conn) return;
    /* Loopback has no socket: dial() sets s_sock to -1, and this test used to
     * read `!s_sock`, so ATDT LOOP silently dropped everything. */
    if (s_sock < 0 && strcmp(s_peer, "loopback") == 0) {
        for (size_t i = 0; i < n; i++) pending_byte(p[i]);
        return;
    }
    if (s_telnet) {
        uint8_t out[600];
        size_t o = 0;
        for (size_t i = 0; i < n && o + 1 < sizeof out; i++) {
            out[o++] = p[i];
            if (p[i] == TN_IAC) out[o++] = TN_IAC;
        }
        n = o;
        p = out;
    }
    if (s_sock >= 0) {
        size_t sent = 0;
        while (sent < n) {
            const int r = send(s_sock, p + sent, n - sent, 0);
            if (r > 0) {
                sent += (size_t)r;
                continue;
            }
            if (r < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
                fd_set wf;
                FD_ZERO(&wf);
                FD_SET(s_sock, &wf);
                struct timeval tv = { .tv_sec = 0, .tv_usec = 50000 };
                if (select(s_sock + 1, NULL, &wf, NULL, &tv) > 0) continue;
                ESP_LOGW(TAG, "send: socket backpressure timeout");
                break;
            }
            ESP_LOGW(TAG, "send: %d", errno);
            hangup(true);
            break;
        }
    }
}

static void tn_negotiate(const uint8_t *data, int len)
{
    for (int i = 0; i < len; i++) {
        const uint8_t b = data[i];
        switch (s_tn_state) {
        case 0:
            if (b == TN_IAC) s_tn_state = 1;
            else pending_byte(b);
            break;
        case 1:
            if (b == TN_IAC) { pending_byte(TN_IAC); s_tn_state = 0; }
            else if (b == TN_DO || b == TN_DONT || b == TN_WILL || b == TN_WONT) {
                s_tn_cmd = b; s_tn_state = 2;
            } else if (b == TN_SB) s_tn_state = 3;
            else s_tn_state = 0;
            break;
        case 2: {
            const bool ok = (b == TN_OPT_ECHO || b == TN_OPT_SGA);
            uint8_t r[3] = { TN_IAC, TN_WONT, b };
            if (s_tn_cmd == TN_DO) {
                /* Accept only SGA from a server DO; refuse the rest. */
                r[1] = (ok && b == TN_OPT_SGA) ? TN_WILL : TN_WONT;
            } else if (s_tn_cmd == TN_WILL) {
                r[1] = ok ? TN_DO : TN_DONT;
            } else {
                s_tn_state = 0;
                break;
            }
            remote_raw(r, 3);
            s_tn_state = 0;
            break;
        }
        case 3:
            if (b == TN_IAC) s_tn_state = 4;
            break;
        default:
            if (b == TN_SE) s_tn_state = 0;
            else if (b == TN_IAC) s_tn_state = 3;
            break;
        }
    }
}

static void remote_closed(const char *why)
{
    if (s_sock >= 0) { close(s_sock); s_sock = -1; }
    if (!s_conn) return;
    ESP_LOGI(TAG, "%s: %s", s_peer, why);
    s_conn = false;
    s_online = false;
    update_lines();
    result(3);                       /* NO CARRIER */
}

static void service_socket(void)
{
    if (s_sock < 0) return;
    uint8_t buf[512];
    /* Leave the bytes in the socket while the Apple is behind: TCP holds the
     * sender back, where a full pending ring would drop them. */
    size_t queued = PENDING_SZ;
    if (lock_rings()) { queued = ring_count(&s_pending); unlock_rings(); }
    if (queued + 4 * sizeof buf >= PENDING_SZ) return;
    /* Bounded per tick: a BBS dumping a file kept recv() returning a full
     * buffer forever, which starved pacing, DTR, the +++ escape and the
     * online state for as long as the transfer lasted. */
    for (int i = 0; i < 4; i++) {
        const int n = recv(s_sock, buf, sizeof buf, 0);
        if (n > 0) {
            if (s_telnet) tn_negotiate(buf, n);
            else pending_bytes(buf, (size_t)n);
            if (n < (int)sizeof buf) break;
            continue;
        }
        if (n == 0) { remote_closed("closed by peer"); return; }
        if (errno == EAGAIN || errno == EWOULDBLOCK) return;
        remote_closed("socket error");
        return;
    }
}

/* ------------------------------------------------------------ connection */

static int open_socket(const char *host, int port, int timeout_ms)
{
    char portstr[8];
    snprintf(portstr, sizeof portstr, "%d", port);
    struct addrinfo hints = { 0 };
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    struct addrinfo *res = NULL;
    if (getaddrinfo(host, portstr, &hints, &res) != 0 || !res) {
        ESP_LOGW(TAG, "getaddrinfo(%s) failed", host);
        return -1;
    }
    int s = socket(res->ai_family, res->ai_socktype, 0);
    if (s < 0) { freeaddrinfo(res); return -1; }

    const int flags = fcntl(s, F_GETFL, 0);
    fcntl(s, F_SETFL, flags | O_NONBLOCK);
    int r = connect(s, res->ai_addr, res->ai_addrlen);
    freeaddrinfo(res);
    if (r < 0 && errno != EINPROGRESS) { close(s); return -1; }
    if (r < 0) {
        fd_set wf;
        FD_ZERO(&wf);
        FD_SET(s, &wf);
        struct timeval tv = { .tv_sec = timeout_ms / 1000, .tv_usec = (timeout_ms % 1000) * 1000 };
        r = select(s + 1, NULL, &wf, NULL, &tv);
        int err = 0;
        socklen_t el = sizeof err;
        if (r <= 0 || getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &el) != 0 || err != 0) {
            close(s);
            return -1;
        }
    }
    return s;
}

static void connected(void)
{
    s_conn = true;
    s_online = true;
    s_plus = 0;
    update_lines();
    ESP_LOGI(TAG, "connected to %s", s_peer);
    char extra[24];
    snprintf(extra, sizeof extra, " %d", s_card_baud);
    result_extra(1, extra);
}

static void hangup(bool with_result)
{
    if (s_sock >= 0) { close(s_sock); s_sock = -1; }
    s_conn = false;
    s_online = false;
    s_plus = 0;
    update_lines();
    if (with_result) result(3);
}

static void dial_task(void *arg)
{
    (void)arg;
    s_dial_sock = open_socket(s_dial_host, s_dial_port, 10000);
    s_dial_state = 2;
    vTaskDelete(NULL);
}

/* The worker's answer, taken in the modem task. */
static void dial_finish(void)
{
    const int s = s_dial_sock;
    s_dial_state = 0;
    if (s_dial_abort) {                  /* NO CARRIER was already said */
        if (s >= 0) close(s);
        return;
    }
    if (s < 0) { result(3); return; }    /* NO CARRIER */
    s_sock = s;
    s_telnet = true;
    s_tn_state = 0;
    connected();
}

/* A key or a DTR drop while dialling gives the call up, as a modem does. */
static void dial_abort(void)
{
    if (s_dial_state == 0 || s_dial_abort) return;
    s_dial_abort = true;
    ESP_LOGI(TAG, "dial to %s abandoned", s_peer);
    result(3);
}

static void dial(const char *addr)
{
    if (s_conn) { result(4); return; }
    if (s_dial_state != 0) { result(7); return; }   /* BUSY: an abandoned dial is still unwinding */
    if (!addr || !*addr) { result(4); return; }

    if (strcasecmp(addr, "LOOP") == 0) {
        snprintf(s_peer, sizeof s_peer, "loopback");
        s_telnet = false;
        s_sock = -1;
        connected();
        return;
    }

    char host[64];
    int port = 23;
    const char *colon = strrchr(addr, ':');
    if (colon && colon != addr && atoi(colon + 1) > 0) {
        const size_t hlen = (size_t)(colon - addr);
        if (hlen >= sizeof host) { result(4); return; }
        memcpy(host, addr, hlen);
        host[hlen] = '\0';
        const long p = strtol(colon + 1, NULL, 10);
        if (p < 1 || p > 65535) { result(4); return; }   /* a port that is not a port */
        port = (int)p;
    } else {
        const size_t hlen = strlen(addr);
        if (hlen >= sizeof host) { result(4); return; }
        memcpy(host, addr, hlen + 1);
    }
    if (!*host) { result(4); return; }

    snprintf(s_peer, sizeof s_peer, "%s:%d", host, port);
    ESP_LOGI(TAG, "dialling %s", s_peer);
    snprintf(s_dial_host, sizeof s_dial_host, "%s", host);
    s_dial_port = port;
    s_dial_abort = false;
    s_dial_sock = -1;
    s_dial_state = 1;
    if (xTaskCreate(dial_task, "ssc_dial", 4096, NULL, SSC_TASK_PRIO, NULL) != pdPASS) {
        s_dial_state = 0;
        result(3);                   /* NO CARRIER */
    }
}

/* ---------------------------------------------------------- AT interpreter */

static int read_num(const char **ps)
{
    const char *s = *ps;
    int n = 0;
    /* A register index typed on the //e (ATS9999999999=1) used to overflow a
     * signed int; the value only ever selects a register or a baud code. */
    while (*s >= '0' && *s <= '9') {
        if (n < 100000) n = n * 10 + (*s - '0');
        s++;
    }
    *ps = s;
    return n;
}

static void command_body(const char *body);

static void do_line(char *line)
{
    while (*line == ' ') line++;
    char *end = line + strlen(line);
    while (end > line && (end[-1] == ' ' || end[-1] == '\r')) *--end = '\0';
    if (!*line) return;

    if (strncasecmp(line, "AT", 2) == 0) {
        snprintf(s_last, sizeof s_last, "%s", line);
        command_body(line + 2);
    } else if (strcmp(line, "A/") == 0) {
        if (s_last[0]) command_body(s_last + 2);
    }
    /* Anything else is not an AT line: a real modem ignores it. */
}

static void command_body(const char *s)
{
    while (*s) {
        while (*s == ' ') s++;
        if (!*s) break;
        const char c = (char)toupper((unsigned char)*s++);

        if (c == '&') {
            const char d = (char)toupper((unsigned char)*s);
            if (*s) s++;
            const int n = read_num(&s);
            if (d == 'F') { hangup(false); s_echo = true; s_verbose = true; s_quiet = false;
                            s_dcd_mode = 1; s_dtr_mode = 2; update_lines(); }
            else if (d == 'C') { s_dcd_mode = n ? 1 : 0; update_lines(); }
            else if (d == 'D') s_dtr_mode = n;
            else if (!d || !strchr("KWSV", d)) { result(4); return; }
            continue;
        }

        switch (c) {
        case 'E': s_echo = read_num(&s) != 0; break;
        case 'V': s_verbose = read_num(&s) != 0; break;
        case 'Q': s_quiet = read_num(&s) != 0; break;
        case 'X': case 'M': case 'L': case 'B': (void)read_num(&s); break;
        case 'Z': (void)read_num(&s); hangup(false);
                  s_echo = true; s_verbose = true; s_quiet = false;
                  s_dcd_mode = 1; s_dtr_mode = 2; update_lines(); break;
        case 'H': (void)read_num(&s); hangup(false); break;
        case 'I':
            (void)read_num(&s);
            pending_str("\r\nApple //e Q2e telnet modem (Super Serial Card)\r\n");
            break;
        case 'S': {
            const int r = read_num(&s);
            if (*s == '=') {
                s++;
                s_reg[r & 31] = read_num(&s) & 0xFF;
            } else if (*s == '?') {
                s++;
                char b[16];
                snprintf(b, sizeof b, "\r\n%03d\r\n", s_reg[r & 31]);
                pending_str(b);
            }
            break;
        }
        case 'O':
            (void)read_num(&s);
            if (!s_conn) { result(3); return; }
            s_online = true;
            { char e[24]; snprintf(e, sizeof e, " %d", s_card_baud); result_extra(1, e); }
            return;
        case 'A': (void)read_num(&s); result(3); return;     /* nobody calls in */
        case 'D': {
            char addr[80];
            /* T/P is a dial modifier only right after the D: "ATD pine.net"
             * used to dial "ine.net".
             * ponytail: "ATDtelehack.com" (no T, no space) still loses its t;
             * the Hayes syntax cannot tell that from ATDT. */
            if (*s == 'T' || *s == 't' || *s == 'P' || *s == 'p') s++;
            while (*s == ' ') s++;
            snprintf(addr, sizeof addr, "%s", s);
            for (char *p = addr; *p; p++) if (*p == ';' || *p == ',' || *p == ' ') *p = '\0';
            dial(addr);
            return;
        }
        default:
            result(4);
            return;
        }
    }
    result(0);
}

/* ------------------------------------------------------------- card side */

static void card_byte(uint8_t b)
{
    const int64_t now = esp_timer_get_time() / 1000;

    if (s_dial_state == 1 && !s_dial_abort) {   /* the key that abandons the call is not a command */
        if ((b & 0x7F) != '\n') dial_abort();   /* a terminal's LF after the ATD line's CR is not a key */
        return;
    }

    if (s_online) {
        const bool is_plus = (b & 0x7F) == s_reg[2];
        const int guard = (s_reg[12] > 0 ? s_reg[12] : 50) * 20;
        if (is_plus && (s_plus > 0 || now - s_last_rx >= guard)) {
            s_plus++;
            if (s_plus == 3) s_esc_at = now;
        } else {
            s_plus = 0;
        }
        s_last_rx = now;
        remote_send(&b, 1);
        return;
    }

    s_last_rx = now;
    const char c = (char)(b & 0x7F);

    if (c == '\r') {
        echo_bytes("\r\n", 2);
        char line[sizeof s_line];
        const size_t n = s_line_len;
        memcpy(line, s_line, n);
        line[n] = '\0';
        s_line_len = 0;
        do_line(line);
        return;
    }
    if (c == 0x08 || c == 0x7F) {
        if (s_line_len) {
            s_line_len--;
            echo_bytes("\b \b", 3);
        }
        return;
    }
    if ((unsigned char)c < 0x20) return;
    echo_bytes(&c, 1);
    if (s_line_len + 1 < sizeof s_line) s_line[s_line_len++] = c;
}

/* --------------------------------------------------------------- pacing */

static void pace(int64_t now)
{
    int64_t dt = now - s_last_tick;
    if (dt <= 0) return;
    if (dt > 1000) dt = 1000;                 /* a stall must not become a burst */
    s_last_tick = now;

    s_credit_q += (int64_t)s_card_baud * dt;  /* bytes * 10000 */
    int64_t n = s_credit_q / 10000;
    if (n <= 0) return;
    if (n > 128) n = 128;
    s_credit_q -= n * 10000;

    if (lock_rings()) {
        /* Only what the to-card ring can take: a byte popped from pending with
         * nowhere to go used to be lost.  The rest waits for the SPI task. */
        const int64_t room = (int64_t)(s_to_card.cap - 1 - ring_count(&s_to_card));
        if (n > room) n = room;
        uint8_t b;
        while (n-- > 0 && ring_pop(&s_pending, &b)) ring_push(&s_to_card, b);
        unlock_rings();
    }
}

/* ------------------------------------------------------------ modem task */

static void modem_task(void *arg)
{
    (void)arg;
    s_last_tick = esp_timer_get_time() / 1000;

    for (;;) {
        const int64_t now = esp_timer_get_time() / 1000;

        /* the card's registers: DTR and the baud rate the Apple programmed */
        const uint8_t cmd = s_card_cmd;
        const uint8_t ctrl = s_card_ctrl;
        const int baud = s_baud_table[ctrl & 0x0F];
        const bool dtr = (cmd & Q2E_SSC_CMD_DTR) != 0;
        if (baud != s_card_baud) s_card_baud = baud;
        if (s_card_dtr && !dtr && s_dtr_mode == 2) {
            if (s_conn) {
                ESP_LOGI(TAG, "DTR dropped: hanging up");
                hangup(true);
            } else {
                dial_abort();
            }
        }
        s_card_dtr = dtr;
        if (s_dial_state == 2) dial_finish();
        if (s_hangup_req) {
            s_hangup_req = false;
            if (s_conn) {
                ESP_LOGI(TAG, "hangup requested");
                hangup(true);
            } else {
                dial_abort();
            }
        }

        /* bytes the Apple typed */
        for (;;) {
            uint8_t batch[64];
            size_t n = 0;
            if (!lock_rings()) break;
            while (n < sizeof batch && ring_pop(&s_from_card, &batch[n])) n++;
            unlock_rings();
            if (n == 0) break;
            for (size_t i = 0; i < n; i++) card_byte(batch[i]);
            if (n < sizeof batch) break;
        }

        service_socket();

        /* +++ escape: three quiet pluses, then a quiet guard time */
        const int guard = (s_reg[12] > 0 ? s_reg[12] : 50) * 20;
        if (s_online && s_plus == 3 && now - s_esc_at >= guard && now - s_last_rx >= guard) {
            s_plus = 0;
            s_online = false;
            ESP_LOGI(TAG, "+++: command mode");
            result(0);
        }

        pace(now);
        update_lines();
        vTaskDelay(pdMS_TO_TICKS(SSC_TICK_MS));
    }
}

/* ------------------------------------------------------------- public API */

void ssc_modem_start(void)
{
    if (s_ring_mux) return;                  /* already started */
    s_pending_mem = heap_caps_malloc(PENDING_SZ, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (!s_pending_mem) s_pending_mem = malloc(PENDING_SZ);
    if (!s_pending_mem) { ESP_LOGE(TAG, "no pending ring memory"); return; }
    s_pending.buf = s_pending_mem;
    s_ring_mux = xSemaphoreCreateMutex();
    if (!s_ring_mux) {
        free(s_pending_mem);
        s_pending_mem = NULL;
        s_pending.buf = NULL;
        ESP_LOGE(TAG, "no mutex");
        return;
    }

    memset(s_reg, 0, sizeof s_reg);
    s_reg[2] = 43;                           /* '+' */
    s_reg[12] = 50;                          /* escape guard, 1/50 s units */
    s_card_baud = 9600;
    s_line_dsr = true;
    s_card_status = Q2E_SSC_ST_TDRE;
    s_card_cmd = 0;
    s_card_ctrl = 0x0E;                      /* 9600 8N1 until the Apple says otherwise */

    if (xTaskCreate(modem_task, "ssc_modem", SSC_TASK_STACK, NULL, SSC_TASK_PRIO, NULL) != pdPASS) {
        ESP_LOGE(TAG, "task create failed");
    }
}

void ssc_modem_card_rx(uint8_t b)
{
    if (!lock_rings()) return;
    ring_push(&s_from_card, b);
    unlock_rings();
}

void ssc_modem_card_regs(uint8_t status, uint8_t cmd, uint8_t ctrl)
{
    s_card_status = status;
    s_card_cmd = cmd;
    s_card_ctrl = ctrl;
}

size_t ssc_modem_take_tx(uint8_t *buf, size_t max)
{
    if (!buf || max == 0) return 0;
    if (max > Q2E_SSC_WIN_DATA_MAX) max = Q2E_SSC_WIN_DATA_MAX;
    size_t n = 0;
    if (!lock_rings()) return 0;
    while (n < max) {
        uint8_t b;
        if (!ring_pop(&s_to_card, &b)) break;
        buf[n++] = b;
    }
    unlock_rings();
    return n;
}

bool ssc_modem_lines(uint8_t *bits)
{
    uint8_t v = (uint8_t)((s_line_dcd ? Q2E_SSC_LINE_DCD : 0) |
                          (s_line_dsr ? Q2E_SSC_LINE_DSR : 0));
    if (bits) *bits = v;
    if (s_lines_valid && v == s_lines_last) return false;
    s_lines_valid = true;
    s_lines_last = v;
    return true;
}

esp_err_t ssc_modem_type(const char *line)
{
    if (!s_ring_mux) return ESP_ERR_INVALID_STATE;
    if (!line) return ESP_ERR_INVALID_ARG;
    if (!lock_rings()) return ESP_ERR_TIMEOUT;
    for (const char *p = line; *p; p++) {
        if (!ring_push(&s_from_card, (uint8_t)*p)) { unlock_rings(); return ESP_ERR_NO_MEM; }
    }
    ring_push(&s_from_card, '\r');
    unlock_rings();
    return ESP_OK;
}

void ssc_modem_hangup(void)
{
    s_hangup_req = true;
}

void ssc_modem_status_json(char *out, size_t n)
{
    if (!out || !n) return;
    size_t pending = 0, to_card = 0, from_card = 0;
    /* s_peer is whatever the AT dial string said, so it is escaped before it
     * goes into JSON: a quote in the host used to break GET /api/ssc. */
    char peer[2 * 96];
    size_t p = 0;
    for (const char *s = s_peer; *s && p + 3 < sizeof peer; s++) {
        if (*s == '"' || *s == '\\') peer[p++] = '\\';
        peer[p++] = *s;
    }
    peer[p] = '\0';
    if (lock_rings()) {
        pending = ring_count(&s_pending);
        to_card = ring_count(&s_to_card);
        from_card = ring_count(&s_from_card);
        unlock_rings();
    }
    snprintf(out, n,
             "{\"online\":%s,\"connected\":%s,\"peer\":\"%s\",\"baud\":%d,"
             "\"dtr\":%s,\"dcd\":%s,\"dsr\":%s,\"echo\":%s,\"verbose\":%s,"
             "\"status\":%u,\"cmd\":%u,\"ctrl\":%u,"
             "\"pending\":%u,\"to_card\":%u,\"from_card\":%u}",
             s_online ? "true" : "false", s_conn ? "true" : "false", peer,
             s_card_baud, s_card_dtr ? "true" : "false",
             s_line_dcd ? "true" : "false", s_line_dsr ? "true" : "false",
             s_echo ? "true" : "false", s_verbose ? "true" : "false",
             (unsigned)s_card_status, (unsigned)s_card_cmd, (unsigned)s_card_ctrl,
             (unsigned)pending, (unsigned)to_card, (unsigned)from_card);
}
