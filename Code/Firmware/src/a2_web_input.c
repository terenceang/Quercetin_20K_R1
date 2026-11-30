/*
 * a2_web_input.c - Apple //e Web, REST API & Console Subsystem
 *
 * Implements:
 *  - 28.6 MHz 64-byte SPI link to FPGA
 *  - Keyboard and reset injection
 *  - Disk control and status API (/api/disks, /api/disks/mount, /api/disks/boot)
 *  - Full web user interface for browser control
 */
#include <ctype.h>
#include <stdio.h>
#include <string.h>
#include <inttypes.h>
#include <stdbool.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include "esp_log.h"
#include "esp_timer.h"
#include "esp_err.h"
#include "esp_netif.h"
#include "esp_ota_ops.h"
#include "esp_heap_caps.h"
#include "esp_rom_crc.h"
#include "esp_system.h"
#include "fpga_jtag.h"
#include "fpga_serial.h"
#include "a2_disk.h"
#include "splash_store.h"
#include "esp_http_server.h"
#include "driver/spi_slave.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"

#include "boards_pins.h"
#include "spi_link.h"
#include "a2_web_input.h"
#include "web_assets.h"
#include <unistd.h>
#include "a2_api.h"
#include "a2_live.h"
#include "board_cfg.h"
#include "wifi_ntp.h"
#include "copper_defaults.h"
#include "lwip/sockets.h"
#include "q2e_protocol.h"
#include "rtc_test.h"
#include "ssc_modem.h"
#include "printer.h"
#include "a2_rom.h"

static const char *TAG = "copper_input";

#define SPI_FRAME_LEN Q2E_SPI_FRAME_LEN
/* Every SPI frame is a 64-byte exchange; one timeout, not seven copies. */
#define SPI_XFER_TIMEOUT pdMS_TO_TICKS(100)

/* Smallest and largest body POST /api/disks/upload will replace a disk with:
 * a WOZ header is 256 bytes and a slot 7 volume tops out at 65,535 blocks. */
#define A2_UPLOAD_MIN_BYTES 256u
#define A2_UPLOAD_MAX_BYTES (34u * 1024u * 1024u)

typedef struct {
    bool    raw;
    uint8_t len;
    uint8_t payload[SPI_FRAME_LEN];
} input_pkt_t;

typedef struct {
    uint16_t addr;
    bool     aux;
    size_t   len;
    esp_err_t err;
    uint32_t gen;                 /* bumped per request: the SPI task abandons a stale one */
    volatile bool cancel;         /* the waiter gave up: stop touching DDR3/the FPGA */
} vram_read_req_t;

/* The largest capture is one hi-res page.  The SPI task always writes here and
 * the waiter copies out, so a timeout can never leave the task writing through a
 * buffer the caller has freed (a stalled FPGA used to do exactly that). */
#define VRAM_STAGE_BYTES 8192
static uint8_t s_vram_stage[VRAM_STAGE_BYTES];

static QueueHandle_t s_input_queue = NULL;
static QueueHandle_t s_vram_queue = NULL;
static SemaphoreHandle_t s_vram_mutex = NULL;
static SemaphoreHandle_t s_vram_done_sem = NULL;
static vram_read_req_t s_current_vram_req = {0};
static SemaphoreHandle_t s_status_mux = NULL;
static a2_status_t s_status = {0};
static httpd_handle_t s_httpd = NULL;

/* Typing state and the lock that orders keystrokes against a typed string.
 * Declared here because a2_web_input_start() below creates them. */
static SemaphoreHandle_t s_type_mux = NULL;
static QueueHandle_t     s_type_q = NULL;
static char              s_type_buf[A2_TYPE_MAX];
static void type_task(void *arg);


static const char s_html_page[] =
"<!DOCTYPE html><html><head><meta charset='utf-8'>"
"<meta name='viewport' content='width=device-width,initial-scale=1'>"
"<title>Apple //e - Quercetin 20K</title>"
"<style>"
"body{background:#111;color:#33ff33;font-family:monospace;margin:0;padding:20px;text-align:center;}"
"h1{color:#66ff66;margin-bottom:6px;}"
".panel{background:#1e1e1e;border:1px solid #333;border-radius:8px;max-width:680px;margin:12px auto;padding:15px;box-shadow:0 0 12px rgba(0,255,0,0.15);}"
".badge{display:inline-block;padding:5px 10px;margin:4px;border-radius:4px;background:#2a2a2a;font-weight:bold;font-size:13px;}"
".badge.ok{background:#006600;color:#fff;}"
".badge.wait{background:#664400;color:#ffcc00;}"
".badge.hd{background:#004488;color:#88ddff;}"
"input[type=text]{width:75%;padding:10px;font-size:15px;background:#000;color:#33ff33;border:1px solid #555;border-radius:4px;}"
"button{padding:9px 15px;font-size:14px;font-weight:bold;cursor:pointer;background:#2a5;color:#000;border:none;border-radius:4px;margin:3px;}"
"button:hover{background:#3f7;}"
"button.fn{background:#445;color:#fff;}"
"button.boot{background:#0088cc;color:#fff;}"
"button.boot:hover{background:#00aaff;}"
"button.rst{background:#b22;color:#fff;}"
"button.rst:hover{background:#d33;}"
".grid{display:flex;flex-wrap:wrap;justify-content:center;gap:6px;margin-top:8px;}"
"</style></head><body>"
"<h1>Apple //e on Quercetin 20K</h1>"
"<div class='panel'>"
"  <div>"
"    <span id='b_cpu' class='badge ok'>CPU: RUNNING</span>"
"    <span id='b_stb' class='badge'>STROBE: 0</span>"
"    <span id='b_key' class='badge'>KEY: --</span>"
"    <span id='b_head' class='badge'>HEAD: T0.0</span>"
"  </div>"
"  <div style='margin-top:6px;'>"
"    <span id='b_s6d1' class='badge'>S6D1: --</span>"
"    <span id='b_s7d1' class='badge hd'>S7D1: --</span>"
"  </div>"
"</div>"
"<div class='panel'>"
"  <h3>One-Click OS Boot Presets</h3>"
"  <div class='grid'>"
"    <button class='boot' onclick='bootPreset(\"dos33\")'>Boot DOS 3.3</button>"
"    <button class='boot' onclick='bootPreset(\"prodos\")'>Boot ProDOS 2.4.2</button>"
"    <button class='boot' style='background:#7700aa;' onclick='bootPreset(\"totalreplay\")'>Boot Total Replay (HD)</button>"
"    <button class='rst' onclick='sendReset()'>Ctrl-Reset</button>"
"  </div>"
"</div>"
"<div class='panel'>"
"  <h3>Web Keyboard Input</h3>"
"  <input type='text' id='inp_text' placeholder='Type text or BASIC command...' value='CATALOG'>"
"  <button onclick='typeInput()'>Send & Enter</button>"
"  <button onclick='sendOnly()'>Send Raw</button>"
"  <div style='margin-top:10px;'>"
"    <button class='fn' onclick='sendSpecial(0x0D)'>Return</button>"
"    <button class='fn' onclick='sendSpecial(0x08)'>Backspace</button>"
"    <button class='fn' onclick='sendSpecial(0x1B)'>Esc</button>"
"    <button class='fn' onclick='sendSpecial(0x20)'>Space</button>"
"  </div>"
"</div>"
"<script>"
"async function postAPI(url, data){"
"  return await fetch(url, {method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(data)});"
"}"
"function typeInput(){"
"  const v = document.getElementById('inp_text').value;"
"  postAPI('/api/input', {text: v + '\\r'});"
"}"
"function sendOnly(){"
"  const v = document.getElementById('inp_text').value;"
"  postAPI('/api/input', {text: v});"
"}"
"let inputs = Promise.resolve();"
"function queue(data){ inputs = inputs.then(()=>postAPI('/api/input', data)).catch(()=>{}); }"
"function sendSpecial(code){ queue({key: code}); queue({keys_up: true}); }"
"function sendReset(){"
"  postAPI('/api/input', {action: 'reset'});"
"}"
"function bootPreset(name){"
"  postAPI('/api/disks/boot', {preset: name});"
"}"
"window.addEventListener('keydown', (e)=>{"
"  if(document.activeElement === document.getElementById('inp_text')) return;"
"  if(e.key.length === 1) {"
"    sendSpecial(e.key.charCodeAt(0));"
"    e.preventDefault();"
"  } else if(e.key === 'Enter') {"
"    sendSpecial(0x0D); e.preventDefault();"
"  } else if(e.key === 'Backspace') {"
"    sendSpecial(0x08); e.preventDefault();"
"  } else if(e.key === 'Escape') {"
"    sendSpecial(0x1B); e.preventDefault();"
"  }"
"});"
"setInterval(async()=>{"
"  try{"
"    const res = await fetch('/api/status');"
"    const s = await res.json();"
"    document.getElementById('b_cpu').textContent = s.resb ? 'CPU: RUNNING' : 'CPU: RESET';"
"    document.getElementById('b_cpu').className = s.resb ? 'badge ok' : 'badge wait';"
"    document.getElementById('b_stb').textContent = s.kbd_strobe ? 'STROBE: 1' : 'STROBE: 0';"
"    document.getElementById('b_key').textContent = 'KEY: ' + (s.last_key ? String.fromCharCode(s.last_key & 0x7F) : '--');"
"    const dres = await fetch('/api/disks');"
"    const ds = await dres.json();"
"    document.getElementById('b_head').textContent = 'HEAD: T' + (ds.head / 4).toFixed(1);"
"    document.getElementById('b_s6d1').textContent = ds.s6d1.mounted ? 'S6D1: ' + ds.s6d1.path.split('/').pop() : 'S6D1: (empty)';"
"    document.getElementById('b_s7d1').textContent = ds.s7d1.mounted ? 'S7D1: ' + ds.s7d1.path.split('/').pop() : 'S7D1: (empty)';"
"  }catch(e){}"
"}, 300);"
"</script></body></html>";

static esp_err_t root_get_handler(httpd_req_t *req)
{
    httpd_resp_set_type(req, "text/html");
    httpd_resp_set_hdr(req, "Content-Encoding", "gzip");
    httpd_resp_set_hdr(req, "Cache-Control", "no-cache, no-store, must-revalidate");
    return httpd_resp_send(req, (const char *)web_index_html_gz, web_index_html_gz_len);
}

static esp_err_t retro_get_handler(httpd_req_t *req)
{
    httpd_resp_set_type(req, "text/html");
    return httpd_resp_send(req, s_html_page, HTTPD_RESP_USE_STRLEN);
}



static void set_cors_headers(httpd_req_t *req)
{
    httpd_resp_set_hdr(req, "Access-Control-Allow-Origin", "*");
    httpd_resp_set_hdr(req, "Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS");
    httpd_resp_set_hdr(req, "Access-Control-Allow-Headers", "*, Content-Type, Authorization, X-File-Name, X-A2-Token, x-a2-token");
    httpd_resp_set_hdr(req, "Access-Control-Max-Age", "600");
}

static esp_err_t options_handler(httpd_req_t *req)
{
    set_cors_headers(req);
    httpd_resp_send(req, NULL, 0);
    return ESP_OK;
}

/* Constant-time-ish compare: the token is 16 hex characters, and a network
 * attacker should not be able to walk it one byte at a time. */
static bool token_eq(const char *a, const char *b)
{
    const size_t la = strlen(a), lb = strlen(b);
    unsigned diff = (unsigned)(la ^ lb);
    for (size_t i = 0; i < la && i < lb; i++) diff |= (unsigned)(a[i] ^ b[i]);
    return diff == 0;
}

/* The shared token, from X-A2-Token or ?token= (a WebSocket handshake cannot set
 * a header).  USB is exempt: that path needs the board plugged in. */
/* A client on the board's own access point already gave the code: it is the
 * AP's WPA2 passphrase (wifi_ntp.c).  Judged by the peer address, which a
 * client on the home network cannot fake and still get the TCP answer. */
static bool from_own_ap(httpd_req_t *req)
{
    if (!wifi_ntp_ap_pass()[0]) return false;
    struct sockaddr_storage a;
    socklen_t n = sizeof a;
    if (getpeername(httpd_req_to_sockfd(req), (struct sockaddr *)&a, &n) != 0) return false;
    uint32_t ip;
    if (a.ss_family == AF_INET) {
        ip = ((struct sockaddr_in *)&a)->sin_addr.s_addr;
#if CONFIG_LWIP_IPV6
    } else if (a.ss_family == AF_INET6 &&
               IN6_IS_ADDR_V4MAPPED(&((struct sockaddr_in6 *)&a)->sin6_addr)) {
        ip = ((struct sockaddr_in6 *)&a)->sin6_addr.un.u32_addr[3];
#endif
    } else {
        return false;
    }
    esp_netif_ip_info_t ap;
    if (esp_netif_get_ip_info(esp_netif_get_handle_from_ifkey("WIFI_AP_DEF"), &ap) != ESP_OK) return false;
    return ap.ip.addr && ((ip ^ ap.ip.addr) & ap.netmask.addr) == 0;
}

static bool token_ok(httpd_req_t *req)
{
    if (!board_cfg_auth_on()) return true;
    const char *want = board_cfg_token();
    if (!want || !want[0]) return false;         /* enforced but no token: stay closed */
    if (from_own_ap(req)) return true;

    char given[40] = "";
    if (httpd_req_get_hdr_value_str(req, "X-A2-Token", given, sizeof given) != ESP_OK) {
        char query[300];
        given[0] = '\0';
        if (strchr(req->uri, '?') &&
            httpd_req_get_url_query_str(req, query, sizeof query) == ESP_OK) {
            httpd_query_key_value(query, "token", given, sizeof given);
        }
    }
    /* Typed by a person: "k7pm-3xq9" is the code too. */
    char *o = given;
    for (const char *p = given; *p; p++)
        if (isalnum((unsigned char)*p)) *o++ = (char)toupper((unsigned char)*p);
    *o = '\0';
    return given[0] && token_eq(given, want);
}

static esp_err_t deny_token(httpd_req_t *req)
{
    httpd_resp_set_status(req, "401 Unauthorized");
    httpd_resp_set_type(req, "application/json");
    httpd_resp_set_hdr(req, "WWW-Authenticate", "Token realm=\"q2e\"");
    return httpd_resp_sendstr(req,
        "{\"status\":\"error\",\"message\":\"The board's code is required: it is on the "
        "boot screen under the address (or `auth` on the USB console); send it as X-A2-Token\"}");
}

/* Everything an HTTP handler needs before it may touch the machine. */
bool a2_request_ok(httpd_req_t *req)
{
    return a2_origin_ok(req) && token_ok(req);
}

/* A web page elsewhere must not be able to drive the board from a visitor's browser.
 * Tools send no Origin; the board's own page and a local dev server are allowed. */
/* True when a host:port names this board: localhost, its mDNS name, or one of
 * its own addresses.  Comparing Origin with Host alone let a DNS-rebinding page
 * through, because both carried the attacker's name. */
static bool host_is_us(const char *hp)
{
    char h[80];
    size_t n = 0;
    while (hp && hp[n] && hp[n] != ':' && n < sizeof h - 1) { h[n] = hp[n]; n++; }
    h[n] = '\0';
    if (!h[0]) return false;
    if (!strcasecmp(h, "localhost") || !strcmp(h, "127.0.0.1") || !strcmp(h, "::1")) return true;
    /* A single-label name, or a .local one, is link-local by definition: it
     * cannot be a public domain, which is what DNS rebinding needs.  Without
     * this, browsing the board by a name other than its netif hostname would
     * make every POST fail the Origin check. */
    {
        const size_t hl = strlen(h);
        if (!strchr(h, '.') || (hl > 6 && !strcasecmp(h + hl - 6, ".local"))) return true;
    }

    const char *hostname = NULL;
    esp_netif_t *sta = esp_netif_get_handle_from_ifkey("WIFI_STA_DEF");
    esp_netif_t *ap  = esp_netif_get_handle_from_ifkey("WIFI_AP_DEF");
    if (sta && esp_netif_get_hostname(sta, &hostname) == ESP_OK && hostname && hostname[0]) {
        char local[72];
        snprintf(local, sizeof local, "%s.local", hostname);
        if (!strcasecmp(h, hostname) || !strcasecmp(h, local)) return true;
    }
    for (int i = 0; i < 2; i++) {
        esp_netif_t *netif = i ? ap : sta;
        esp_netif_ip_info_t ip;
        if (!netif || esp_netif_get_ip_info(netif, &ip) != ESP_OK || ip.ip.addr == 0) continue;
        char as_text[16];
        esp_ip4addr_ntoa(&ip.ip, as_text, sizeof as_text);
        if (!strcmp(h, as_text)) return true;
    }
    return false;
}

bool a2_origin_ok(httpd_req_t *req)
{
    char origin[96], host[64] = "";
    const esp_err_t err = httpd_req_get_hdr_value_str(req, "Origin", origin, sizeof origin);
    if (err == ESP_ERR_NOT_FOUND) return true;
    if (err != ESP_OK) return false;
    const char *o = strstr(origin, "://");
    o = o ? o + 3 : origin;
    httpd_req_get_hdr_value_str(req, "Host", host, sizeof host);
    if (!host_is_us(host)) return false;
    if (!strcmp(o, host)) return true;
    for (int i = 0; i < 2; i++) {
        const char *local = i ? "127.0.0.1" : "localhost";
        const size_t n = strlen(local);
        if (!strncmp(o, local, n) && (o[n] == '\0' || o[n] == ':')) return true;
    }
    return false;
}

/* Shared receive buffer for HTTP upload handlers (httpd is single-threaded). */
static uint8_t s_http_rx_buf[8192];

static esp_err_t http_json_err(httpd_req_t *req, const char *status, const char *msg)
{
    httpd_resp_set_status(req, status);
    httpd_resp_set_type(req, "application/json");
    char buf[192];
    snprintf(buf, sizeof buf, "{\"status\":\"error\",\"message\":\"%s\"}", msg);
    return httpd_resp_sendstr(req, buf);
}

static bool http_api_guard(httpd_req_t *req, bool set_json_type)
{
    set_cors_headers(req);
    if (set_json_type) httpd_resp_set_type(req, "application/json");
    if (!a2_origin_ok(req)) {
        http_json_err(req, "403 Forbidden", "origin not allowed");
        return false;
    }
    if (!token_ok(req)) {
        deny_token(req);
        return false;
    }
    return true;
}

static bool http_query_str(httpd_req_t *req, const char *key, char *out, size_t size, bool decode)
{
    char query[300];
    if (httpd_req_get_url_query_str(req, query, sizeof query) != ESP_OK ||
        httpd_query_key_value(query, key, out, size) != ESP_OK) {
        return false;
    }
    if (decode) a2_api_url_decode(out);
    return true;
}

/* A body read that gives up on a silent client.  The handlers used to retry a
 * socket timeout forever, and httpd has one task: a stalled upload froze every
 * route.  20 timeouts is about 100 s of nothing at the default 5 s each. */
static int recv_body(httpd_req_t *req, char *buf, size_t want)
{
    for (int idle = 0; idle < 20; idle++) {
        const int n = httpd_req_recv(req, buf, want);
        if (n != HTTPD_SOCK_ERR_TIMEOUT) return n;
    }
    return HTTPD_SOCK_ERR_TIMEOUT;   /* negative: every caller fails on <= 0 */
}

/* Stream `total` bytes from `req` into `tmp_path`, optionally fsyncing and computing CRC32.
 * Uses a 32 KB PSRAM stdio buffer when available so multi-megabyte uploads land in full
 * multi-sector SD writes rather than per-TCP-MSS 1.4 KB writes. */
static bool recv_to_file_crc(httpd_req_t *req, const char *tmp_path, size_t total, bool do_fsync,
                             size_t *out_wrote, uint32_t *out_crc)
{
    FILE *f = fopen(tmp_path, "wb");
    if (!f) return false;
    uint8_t *io_buf = heap_caps_malloc(32768, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (io_buf) setvbuf(f, (char *)io_buf, _IOFBF, 32768);
    size_t remaining = total, wrote = 0;
    uint32_t crc = 0;
    bool failed = false;
    while (remaining > 0) {
        const int want = remaining > sizeof s_http_rx_buf ? (int)sizeof s_http_rx_buf : (int)remaining;
        const int ret = recv_body(req, (char *)s_http_rx_buf, want);
        if (ret <= 0 || fwrite(s_http_rx_buf, 1, ret, f) != (size_t)ret) {
            failed = true;
            break;
        }
        if (out_crc) crc = esp_rom_crc32_le(crc, s_http_rx_buf, (size_t)ret);
        remaining -= (size_t)ret;
        wrote += (size_t)ret;
    }
    if (!failed && wrote != total) failed = true;
    if (!failed && (fflush(f) != 0 || (do_fsync && fsync(fileno(f)) != 0))) failed = true;
    if (fclose(f) != 0) failed = true;
    free(io_buf);
    if (failed) unlink(tmp_path);
    if (out_wrote) *out_wrote = wrote;
    if (out_crc) *out_crc = crc;
    return !failed;
}

static bool recv_to_file(httpd_req_t *req, const char *tmp_path, size_t total, bool do_fsync, size_t *out_wrote)
{
    return recv_to_file_crc(req, tmp_path, total, do_fsync, out_wrote, NULL);
}

/* POST /api/disks/upload?name=: HTTP only, because the body is the file.  USB has FILE_WRITE.
 * Written beside the target first, so a failed upload leaves the old file alone. */
static esp_err_t disks_upload_post_handler(httpd_req_t *req)
{
    if (!http_api_guard(req, true)) return ESP_OK;

    char fname[128] = {0};
    if (!http_query_str(req, "name", fname, sizeof fname, true)) {
        httpd_req_get_hdr_value_str(req, "X-File-Name", fname, sizeof fname);
    }
    if (!a2_api_disk_name_ok(fname)) {
        return http_json_err(req, "400 Bad Request", "Which file?");
    }

    char crc_hdr[16] = {0};
    bool has_crc = false;
    uint32_t want_crc = 0;
    if (httpd_req_get_hdr_value_str(req, "X-File-CRC32", crc_hdr, sizeof crc_hdr) == ESP_OK && crc_hdr[0]) {
        char *endp = NULL;
        unsigned long v = strtoul(crc_hdr, &endp, 16);
        if (!endp || *endp != '\0') {
            return http_json_err(req, "400 Bad Request", "Invalid X-File-CRC32 header");
        }
        want_crc = (uint32_t)v;
        has_crc = true;
    }

    char fpath[320], tmp[330];
    snprintf(fpath, sizeof fpath, A2_DISKS_DIR "/%s", fname);
    snprintf(tmp, sizeof tmp, "%s.tmp", fpath);
    if (a2_disk_path_mounted(fpath)) {         /* write-back would save the old disk's changes into it */
        return http_json_err(req, "409 Conflict", "That disk is in a drive: eject it first");
    }
    /* A body that is not an image cannot replace one.  Content-Length: 0 used to
     * skip the receive loop entirely and rename an empty file over the target,
     * reporting success. */
    if (req->content_len < A2_UPLOAD_MIN_BYTES || req->content_len > A2_UPLOAD_MAX_BYTES) {
        return http_json_err(req, "400 Bad Request", "Body is not a disk image (256 B to 34 MB)");
    }
    {
        struct statvfs vfs;
        if (statvfs(A2_DISKS_DIR, &vfs) == 0) {
            const uint64_t free_bytes = (uint64_t)vfs.f_bavail * vfs.f_frsize;
            /* the old image is still on the card while the new one arrives */
            if (free_bytes < (uint64_t)req->content_len + 65536u) {
                return http_json_err(req, "507 Insufficient Storage", "Not enough room on the card");
            }
        }
    }

    size_t wrote = 0;
    uint32_t rx_crc = 0;
    bool failed = !recv_to_file_crc(req, tmp, req->content_len, true, &wrote, has_crc ? &rx_crc : NULL);
    if (!failed && has_crc) {
        if (rx_crc != want_crc) {
            unlink(tmp);
            ESP_LOGE(TAG, "Upload %s: transfer CRC mismatch (got %08" PRIX32 ", want %08" PRIX32 ")",
                     fname, rx_crc, want_crc);
            return http_json_err(req, "422 Unprocessable Entity", "Upload corrupted in transit (CRC mismatch)");
        }
        /* Read back from SD card to catch silent card/FAT write errors (parity with USB FILE_WRITE). */
        FILE *vf = fopen(tmp, "rb");
        uint32_t sd_crc = 0;
        size_t sd_total = 0;
        if (vf) {
            uint8_t *rb_buf = heap_caps_malloc(32768, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
            uint8_t *buf = rb_buf ? rb_buf : s_http_rx_buf;
            const size_t bsz = rb_buf ? 32768 : sizeof s_http_rx_buf;
            size_t r;
            while ((r = fread(buf, 1, bsz, vf)) > 0) {
                sd_crc = esp_rom_crc32_le(sd_crc, buf, r);
                sd_total += r;
            }
            free(rb_buf);
            fclose(vf);
        }
        if (!vf || sd_total != wrote || sd_crc != want_crc) {
            unlink(tmp);
            ESP_LOGE(TAG, "Upload %s: SD readback mismatch (%u/%u bytes, crc %08" PRIX32 " vs %08" PRIX32 ")",
                     fname, (unsigned)sd_total, (unsigned)wrote, sd_crc, want_crc);
            return http_json_err(req, "500 Internal Server Error", "Upload failed: SD card readback mismatch");
        }
    }
    if (!failed && a2_disk_path_mounted(fpath)) {
        unlink(tmp);
        return http_json_err(req, "409 Conflict", "That disk was mounted during upload: eject it first");
    }
    if (!failed) {
        /* Keep the old image until the new one has landed.  A bare unlink()
         * meant a failed rename lost both copies. */
        char bak[340];
        snprintf(bak, sizeof bak, "%s.bak", fpath);
        unlink(bak);
        const bool had_old = rename(fpath, bak) == 0;
        if (rename(tmp, fpath) != 0) {
            if (had_old) rename(bak, fpath);
            failed = true;
        } else if (had_old) {
            unlink(bak);
        }
    }
    if (failed) {
        unlink(tmp);
        return http_json_err(req, "500 Internal Server Error", "Upload failed: is the card full?");
    }
    ESP_LOGI(TAG, "Uploaded %s (%u bytes%s)", fname, (unsigned)wrote, has_crc ? ", CRC verified" : "");
    return httpd_resp_sendstr(req, "{\"status\":\"ok\"}");
}

static bool rom_name_ok(const char *s)
{
    if (!s || !s[0] || strlen(s) > 64) return false;
    if (strstr(s, "..") || strchr(s, '/') || strchr(s, '\\')) return false;
    for (const char *p = s; *p; p++) {
        const char c = *p;
        if (!(isalnum((unsigned char)c) || c == '_' || c == '-' || c == '.')) return false;
    }
    return true;
}

static void ota_reboot_task(void *arg)
{
    (void)arg;
    vTaskDelay(pdMS_TO_TICKS(1000));
    esp_restart();
}

/* Hold the 65C02 in reset and pause fpga_reload_watch while a multi-stage
 * HTTP update is in flight, so the //e stays quiet until OTA reboots. */
static bool s_update_screen_shown = false;
static char s_update_profile[32] = {0};

static void extract_update_profile(httpd_req_t *req, char *out, size_t out_sz)
{
    if (!out || out_sz == 0) return;
    out[0] = '\0';
    char raw[32] = {0};
    if (http_query_str(req, "profile", raw, sizeof raw, true)) {
        size_t j = 0;
        for (size_t i = 0; raw[i] && j + 1 < out_sz; i++) {
            const char c = raw[i];
            if (isalnum((unsigned char)c) || c == '_' || c == '-') out[j++] = c;
        }
        out[j] = '\0';
    }
}

/* Its own flag, not fpga_serial's: the stage-gap timer below must not be able
 * to clear the busy a USB FPGA transfer is holding. */
static volatile bool s_update_busy;
static esp_timer_handle_t s_update_timer;
#define UPDATE_STAGE_GAP_US (120 * 1000000LL)   /* longest wait between stages */

bool a2_update_busy(void)
{
    return s_update_busy;
}

/* The update is over without a reboot: a stage failed, or the next one never
 * came (the tab was closed).  The CPU is still held, so with the flag down
 * main.c's reload watchdog restarts Copper, which re-mounts and releases it.
 * Before this the board sat on the update screen until a power cycle. */
static void update_expired(void *arg)
{
    (void)arg;
    s_update_screen_shown = false;
    s_update_busy = false;
}

static void leave_update_mode(void)
{
    if (s_update_timer) esp_timer_stop(s_update_timer);
    update_expired(NULL);
}

/* A stage finished: the next has UPDATE_STAGE_GAP_US to start. */
static void update_stage_done(void)
{
    if (s_update_timer) esp_timer_start_once(s_update_timer, UPDATE_STAGE_GAP_US);
}

static void enter_update_mode(const char *target_profile)
{
    if (!s_update_timer) {
        const esp_timer_create_args_t args = { .callback = update_expired, .name = "a2_update" };
        esp_timer_create(&args, &s_update_timer);
    }
    if (s_update_timer) esp_timer_stop(s_update_timer);   /* not while a stage runs */
    s_update_busy = true;
    a2_sys_hold();
    if (target_profile && target_profile[0] && strcmp(s_update_profile, target_profile) != 0) {
        snprintf(s_update_profile, sizeof s_update_profile, "%s", target_profile);
        s_update_screen_shown = false;
    }
    if (!s_update_screen_shown) {
        s_update_screen_shown = true;
        a2_disk_update_screen(s_update_profile);
    }
}

/* POST /api/update/rom?name=<file>: stage a ROM into /spiffs/roms/<file>. */
static esp_err_t update_rom_post_handler(httpd_req_t *req)
{
    if (!http_api_guard(req, true)) return ESP_OK;

    if (!splash_store_init()) {
        return http_json_err(req, "500 Internal Server Error", "SPIFFS unavailable");
    }

    char name[80] = {0};
    http_query_str(req, "name", name, sizeof name, true);
    if (!rom_name_ok(name)) {
        return http_json_err(req, "400 Bad Request", "invalid ROM name");
    }
    if (req->content_len == 0 || req->content_len > 65536) {
        return http_json_err(req, "400 Bad Request", "invalid ROM length");
    }

    char prof[32];
    extract_update_profile(req, prof, sizeof prof);
    enter_update_mode(prof);

    mkdir("/spiffs/roms", 0755);
    char path[112], tmp[120];
    snprintf(path, sizeof path, "/spiffs/roms/%s", name);
    snprintf(tmp, sizeof tmp, "%s.tmp", path);

    size_t wrote = 0;
    bool failed = !recv_to_file(req, tmp, req->content_len, false, &wrote);
    if (!failed) {
        unlink(path);
        if (rename(tmp, path) != 0) failed = true;
    }
    if (failed) {
        unlink(tmp);
        leave_update_mode();
        return http_json_err(req, "500 Internal Server Error", "ROM write failed");
    }
    update_stage_done();
    ESP_LOGI(TAG, "HTTP staged ROM %s (%u bytes)", name, (unsigned)wrote);
    return httpd_resp_sendstr(req, "{\"status\":\"ok\"}");
}

/* POST /api/update/fpga?sram=0|1&sum=<hex>&crc=<hex>: program FPGA over JTAG. */
static esp_err_t update_fpga_post_handler(httpd_req_t *req)
{
    if (!http_api_guard(req, true)) return ESP_OK;

    if (req->content_len == 0 || req->content_len > (4u * 1024u * 1024u)) {
        return http_json_err(req, "400 Bad Request", "invalid bitstream size");
    }

    char sram_str[8] = {0}, sum_str[16] = {0}, crc_str[16] = {0};
    bool sram_only = http_query_str(req, "sram", sram_str, sizeof sram_str, false) && (sram_str[0] == '1');
    uint32_t sum = http_query_str(req, "sum", sum_str, sizeof sum_str, false) ? (uint32_t)strtoul(sum_str, NULL, 16) : 0;
    uint32_t want_crc = 0;
    const bool has_crc = http_query_str(req, "crc", crc_str, sizeof crc_str, false);
    if (has_crc) want_crc = (uint32_t)strtoul(crc_str, NULL, 16);

    uint32_t idcode = 0;
    if (fpga_jtag_read_idcode(&idcode) != ESP_OK) {
        return http_json_err(req, "503 Service Unavailable", "No FPGA IDCODE (check JP1 shunt)");
    }

    uint8_t *buf = heap_caps_malloc(req->content_len, MALLOC_CAP_SPIRAM);
    if (!buf) {
        return http_json_err(req, "500 Internal Server Error", "No PSRAM for bitstream");
    }

    size_t got = 0;
    while (got < req->content_len) {
        const int ret = recv_body(req, (char *)buf + got, req->content_len - got);
        if (ret <= 0) {
            heap_caps_free(buf);
            return http_json_err(req, "400 Bad Request", "Bitstream upload interrupted");
        }
        got += (size_t)ret;
    }

    const uint32_t actual_crc = esp_rom_crc32_le(0, buf, got);
    if (has_crc && actual_crc != want_crc) {
        heap_caps_free(buf);
        return http_json_err(req, "400 Bad Request", "Bitstream CRC mismatch");
    }

    char prof[32];
    extract_update_profile(req, prof, sizeof prof);
    enter_update_mode(prof);
    const esp_err_t e = sram_only ? fpga_jtag_load_sram_bin(buf, got, sum)
                                  : fpga_jtag_write_flash_bin(buf, got);
    heap_caps_free(buf);

    if (e != ESP_OK) {
        leave_update_mode();
        return http_json_err(req, e == ESP_ERR_INVALID_ARG ? "400 Bad Request" : "500 Internal Server Error",
                             "FPGA programming failed");
    }
    /* FPGA reload clears its framebuffer; redraw the update notice for Stage 3 (OTA). */
    a2_disk_update_screen(s_update_profile);
    update_stage_done();
    ESP_LOGI(TAG, "HTTP programmed FPGA (%s, %u bytes)", sram_only ? "SRAM" : "FLASH", (unsigned)got);
    return httpd_resp_sendstr(req, "{\"status\":\"ok\"}");
}

/* POST /api/update/ota: stream firmware_app.bin into inactive OTA partition and reboot. */
static esp_err_t update_ota_post_handler(httpd_req_t *req)
{
    if (!http_api_guard(req, true)) return ESP_OK;

    const esp_partition_t *part = esp_ota_get_next_update_partition(NULL);
    if (!part) {
        return http_json_err(req, "500 Internal Server Error", "no OTA partition available");
    }
    if (req->content_len < 65536 || req->content_len > part->size) {
        return http_json_err(req, "400 Bad Request", "invalid OTA image size");
    }

    ESP_LOGI(TAG, "HTTP OTA begin: %u bytes -> %s", (unsigned)req->content_len, part->label);
    char prof[32];
    extract_update_profile(req, prof, sizeof prof);
    enter_update_mode(prof);
    esp_ota_handle_t handle = 0;
    esp_err_t err = esp_ota_begin(part, OTA_WITH_SEQUENTIAL_WRITES, &handle);
    if (err != ESP_OK) {
        leave_update_mode();
        return http_json_err(req, "500 Internal Server Error", "esp_ota_begin failed");
    }

    size_t remaining = req->content_len, wrote = 0;
    bool failed = false;
    while (remaining > 0) {
        const int want = remaining > sizeof s_http_rx_buf ? (int)sizeof s_http_rx_buf : (int)remaining;
        const int ret = recv_body(req, (char *)s_http_rx_buf, want);
        if (ret <= 0 || esp_ota_write(handle, s_http_rx_buf, ret) != ESP_OK) {
            failed = true;
            break;
        }
        remaining -= (size_t)ret;
        wrote += (size_t)ret;
    }

    if (failed || wrote != req->content_len) {
        esp_ota_abort(handle);
        leave_update_mode();
        return http_json_err(req, "500 Internal Server Error", "OTA write failed");
    }
    if (esp_ota_end(handle) != ESP_OK) {
        leave_update_mode();
        return http_json_err(req, "500 Internal Server Error", "OTA validation failed");
    }
    if (esp_ota_set_boot_partition(part) != ESP_OK) {
        leave_update_mode();
        return http_json_err(req, "500 Internal Server Error", "failed to set OTA boot partition");
    }

    /* Reset machine settings & drives to the new profile's defaults on the next boot only. */
    board_cfg_mark_flashed();

    ESP_LOGI(TAG, "HTTP OTA complete (%u bytes -> %s), rebooting...", (unsigned)wrote, part->label);
    httpd_resp_sendstr(req, "{\"status\":\"ok\",\"rebooting\":true}");
    xTaskCreate(ota_reboot_task, "ota_reboot", 2048, NULL, 5, NULL);
    return ESP_OK;
}

/* POST /api/splash: HTTP only, because the body is the artwork itself (6400
 * bytes: 160 rows x 40, y order).  Same temporary-file discipline as the disk
 * upload, so a failed write leaves the previous splash alone. */
static esp_err_t splash_upload_post_handler(httpd_req_t *req)
{
    if (!http_api_guard(req, true)) return ESP_OK;

    if (!splash_store_init()) {
        return http_json_err(req, "500 Internal Server Error", "no splash storage");
    }
    if (req->content_len != SPLASH_ART_BYTES) {
        return http_json_err(req, "400 Bad Request", "body must be exactly 6400 bytes (160 x 40, y order)");
    }

    int got = 0, remaining = req->content_len;
    while (remaining > 0) {
        const int ret = recv_body(req, (char *)s_http_rx_buf + got, remaining);
        if (ret <= 0) {
            return http_json_err(req, "400 Bad Request", "short upload");
        }
        got += ret;
        remaining -= ret;
    }
    if (!splash_store_write(s_http_rx_buf, SPLASH_ART_BYTES)) {
        return http_json_err(req, "500 Internal Server Error", "could not save the splash");
    }
    return httpd_resp_sendstr(req, "{\"status\":\"ok\",\"bytes\":\"6400\"}");
}

/* ---- deferred work -------------------------------------------------------
 * The httpd task is single.  A mount streams a whole WOZ image (a 1 MB image is
 * ~19 400 SPI frames), a boot preset chains mounts and a reset, and a Wi-Fi scan
 * blocks for seconds -- all of it used to freeze every other route, including
 * the UI's 300 ms poll of /api/status.  A client that can wait asks for
 * ?async=1 and gets 202 plus a job id; /api/status reports how that job went.
 * Without the flag nothing changes, so older clients and the USB console keep
 * the synchronous answer. */
#define A2_JOB_SLOTS 4

typedef struct {
    volatile int state;          /* 0 free, 1 queued or running, 2 done */
    int  http_status;
    uint32_t id;
    char method[8], path[64], query[300], body[512];
} a2_job_t;

static a2_job_t s_jobs[A2_JOB_SLOTS];
static QueueHandle_t s_job_q;
static uint32_t s_job_seq;
static portMUX_TYPE s_job_mux = portMUX_INITIALIZER_UNLOCKED;

/* Routes whose work is worth deferring: action, not data.  A capture returns the
 * image itself, so it stays synchronous (the fix for that one is a cached
 * image, not a queue). */
static bool route_can_defer(const char *method, const char *path)
{
    static const char *const k_defer[] = {
        "/api/disks/mount", "/api/disks/unmount", "/api/disks/boot",
        "/api/wifi", "/api/wifi/scan", "/api/ntp", "/api/system/reset",
    };
    if (strcmp(method, "GET") != 0 && strcmp(method, "POST") != 0) return false;
    for (size_t i = 0; i < sizeof k_defer / sizeof k_defer[0]; i++)
        if (!strcmp(path, k_defer[i])) return true;
    return false;
}

static void job_task(void *arg)
{
    for (;;) {
        int slot = -1;
        if (xQueueReceive(s_job_q, &slot, portMAX_DELAY) != pdTRUE) continue;
        a2_job_t *j = &s_jobs[slot];
        a2_api_req_t in = { .query = j->query[0] ? j->query : NULL,
                            .body  = j->body[0]  ? j->body  : NULL };
        a2_api_resp_t r;
        a2_api_call(j->method, j->path, &in, &r);
        const int status = r.status;
        a2_api_free(&r);
        portENTER_CRITICAL(&s_job_mux);
        j->http_status = status;
        j->state = 2;
        portEXIT_CRITICAL(&s_job_mux);
    }
}

static bool job_submit(const char *method, const char *path, const char *query, const char *body)
{
    if (!s_job_q) return false;
    /* A free slot, else the oldest finished one.  A done job keeps its slot so
     * /api/status can report it, but nothing ever freed one: the fifth job
     * since boot, and every one after, was refused with 429. */
    portENTER_CRITICAL(&s_job_mux);
    int slot = -1;
    for (int i = 0; i < A2_JOB_SLOTS; i++) {
        const int st = s_jobs[i].state;
        if (st == 0) { slot = i; break; }
        if (st == 2 && (slot < 0 || s_jobs[i].id < s_jobs[slot].id)) slot = i;
    }
    if (slot < 0) {
        portEXIT_CRITICAL(&s_job_mux);
        return false;   /* every slot queued or running */
    }
    a2_job_t *j = &s_jobs[slot];
    j->state = 1;
    j->http_status = 0;
    j->id = ++s_job_seq;
    portEXIT_CRITICAL(&s_job_mux);

    snprintf(j->method, sizeof j->method, "%s", method);
    snprintf(j->path, sizeof j->path, "%s", path);
    snprintf(j->query, sizeof j->query, "%s", query ? query : "");
    snprintf(j->body, sizeof j->body, "%s", body ? body : "");
    const int idx = slot;
    if (xQueueSend(s_job_q, &idx, 0) == pdTRUE) return true;
    portENTER_CRITICAL(&s_job_mux);
    j->state = 0;
    portEXIT_CRITICAL(&s_job_mux);
    return false;
}

void a2_job_last(uint32_t *id, int *state, int *http_status)
{
    portENTER_CRITICAL(&s_job_mux);
    const a2_job_t *best = NULL;
    for (int i = 0; i < A2_JOB_SLOTS; i++) {
        if (!s_jobs[i].state) continue;
        if (!best || s_jobs[i].id > best->id) best = &s_jobs[i];
    }
    if (!best) {
        *id = 0; *state = 0; *http_status = 0;
    } else {
        *id = best->id;
        *state = best->state;
        *http_status = best->http_status;
    }
    portEXIT_CRITICAL(&s_job_mux);
}

static const char *api_method_str(int method)
{
    return method == HTTP_POST ? "POST" : method == HTTP_DELETE ? "DELETE" : "GET";
}

/* "The HTTP side of a2_api.c." */
static esp_err_t api_http_handler(httpd_req_t *req)
{
    if (!http_api_guard(req, false)) return ESP_OK;

    char query[300], body[512];
    a2_api_req_t in = { .query = NULL, .body = NULL };
    if (httpd_req_get_url_query_str(req, query, sizeof query) == ESP_OK) in.query = query;
    if (req->content_len >= sizeof body) return http_json_err(req, "400 Bad Request", "body too long");
    for (size_t got = 0, idle = 0; got < req->content_len; ) {
        const int n = httpd_req_recv(req, body + got, req->content_len - got);
        if (n == HTTPD_SOCK_ERR_TIMEOUT) {
            if (++idle > 20) return ESP_FAIL;    /* a client that never finishes */
            continue;
        }
        if (n <= 0) return ESP_FAIL;
        idle = 0;
        got += (size_t)n;
    }
    if (req->content_len) {
        body[req->content_len] = '\0';
        in.body = body;
    }

    a2_api_resp_t r;
    char path[64];
    snprintf(path, sizeof path, "%.*s", (int)strcspn(req->uri, "?"), req->uri);
    const char *method = api_method_str(req->method);

    /* A client that can wait gets the work off this task.  Everything else keeps
     * the synchronous answer, so no existing client changes behaviour. */
    char async[8] = "";
    if (in.query && httpd_query_key_value(in.query, "async", async, sizeof async) == ESP_OK &&
        async[0] && strcmp(async, "0") != 0 && route_can_defer(method, path)) {
        if (!job_submit(method, path, in.query, in.body)) {
            return http_json_err(req, "429 Too Many Requests", "too many jobs in flight");
        }
        uint32_t jid = 0; int jstate = 0, jstatus = 0;
        a2_job_last(&jid, &jstate, &jstatus);
        char body_out[80];
        snprintf(body_out, sizeof body_out, "{\"status\":\"accepted\",\"job\":%u}", (unsigned)jid);
        httpd_resp_set_status(req, "202 Accepted");
        httpd_resp_set_type(req, "application/json");
        return httpd_resp_sendstr(req, body_out);
    }

    a2_api_call(method, path, &in, &r);

    static const struct { int code; const char *text; } k_status[] = {
        { 200, "OK" }, { 202, "Accepted" }, { 400, "Bad Request" }, { 403, "Forbidden" },
        { 404, "Not Found" }, { 405, "Method Not Allowed" }, { 409, "Conflict" },
        { 413, "Payload Too Large" }, { 416, "Range Not Satisfiable" },
        { 503, "Service Unavailable" }, { 507, "Insufficient Storage" },
    };
    const char *reason = "Internal Server Error";
    for (size_t i = 0; i < sizeof k_status / sizeof k_status[0]; i++)
        if (k_status[i].code == r.status) { reason = k_status[i].text; break; }
    char status[40];
    snprintf(status, sizeof status, "%d %s", r.status, reason);
    httpd_resp_set_status(req, status);
    httpd_resp_set_type(req, r.type);
    httpd_resp_set_hdr(req, "Cache-Control", "no-store");
    httpd_resp_set_hdr(req, "Access-Control-Expose-Headers", "X-Capture-Partial, X-Capture-Path");
    for (int i = 0; i < 2; i++)
        if (r.hdr[i][0]) httpd_resp_set_hdr(req, r.hdr[i][0], r.hdr[i][1]);
    const esp_err_t err = httpd_resp_send(req, (const char *)r.data, r.len);
    a2_api_free(&r);
    return err;
}

/* Lightweight mobile-first Wi-Fi Setup page for the SoftAP Captive Portal (/setup).
 * Loads instantly inside iOS/Android Captive Network Assistant without the 300 KB Web UI. */
static const char k_setup_html[] =
    "<!doctype html><html><head><meta charset=utf-8>"
    "<meta name=viewport content='width=device-width,initial-scale=1'>"
    "<title>Quercetin //e Wi-Fi Setup</title>"
    "<style>"
    "*{box-sizing:border-box;font-family:-apple-system,system-ui,sans-serif}"
    "body{margin:0;background:#111418;color:#e6edf3;padding:16px;max-width:460px;margin:auto}"
    "h1{font-size:20px;margin:6px 0 4px;color:#58d68d}p.sub{margin:0 0 16px;color:#8b949e;font-size:13px}"
    ".card{background:#1b2028;border:1px solid #2d3542;border-radius:10px;padding:14px;margin-bottom:14px}"
    "label{display:block;font-size:12px;color:#9da7b3;margin:8px 0 4px}"
    "input[type=text],input[type=password]{width:100%;padding:10px;border-radius:7px;border:1px solid #353f4f;background:#0f1318;color:#fff;font-size:15px}"
    ".row{display:flex;align-items:center;justify-content:space-between;gap:8px;margin-top:10px}"
    "button{background:#2ea043;color:#fff;border:0;border-radius:8px;padding:11px 16px;font-size:15px;font-weight:600;cursor:pointer;width:100%}"
    "button.sec{background:#2d3542;width:auto;padding:7px 12px;font-size:13px}"
    "button:disabled{opacity:.55}"
    ".net{display:flex;justify-content:space-between;align-items:center;padding:10px;border-radius:7px;cursor:pointer;border:1px solid transparent;margin-top:6px;background:#131820}"
    ".net:hover,.net.sel{border-color:#58d68d;background:#17221d}"
    ".sig{font-size:12px;color:#8b949e}"
    "#st{margin-top:10px;font-size:13px;padding:10px;border-radius:7px;display:none}"
    ".ok{display:block!important;background:#163022;color:#7ee787;border:1px solid #2ea043}"
    ".err{display:block!important;background:#35191c;color:#ff8b8b;border:1px solid #da3633}"
    ".info{display:block!important;background:#1a2636;color:#79c0ff;border:1px solid #388bfd}"
    "a{color:#58a6ff;text-decoration:none;font-size:13px}"
    "</style></head><body>"
    "<h1>Quercetin //e 20K</h1>"
    "<p class=sub>Connect your Apple //e to your Wi-Fi network</p>"
    "<div class=card>"
    "<div class=row style='margin-top:0'><strong style='font-size:14px'>Nearby Wi-Fi Networks</strong>"
    "<button class=sec id=scanBtn onclick='scan()'>Rescan</button></div>"
    "<div id=list style='margin-top:6px;font-size:13px;color:#8b949e'>Scanning...</div>"
    "</div>"
    "<div class=card>"
    "<label for=ssid>Wi-Fi Network (SSID)</label>"
    "<input id=ssid type=text maxlength=32 placeholder='Tap a network above or type name'>"
    "<label for=pass>Password (leave blank for open network)</label>"
    "<input id=pass type=password maxlength=63 placeholder='Wi-Fi password'>"
    "<div class=row><label style='margin:0;display:flex;align-items:center;gap:6px;cursor:pointer'>"
    "<input type=checkbox onchange=\"document.getElementById('pass').type=this.checked?'text':'password'\"> Show password</label></div>"
    "<div style='margin-top:14px'><button id=goBtn onclick='join()'>Connect &amp; Save</button></div>"
    "<div id=st></div>"
    "</div>"
    "<div style='text-align:center;margin-top:8px'><a href='/'>Open Full Apple //e Web UI</a></div>"
    "<script>"
    "function msg(c,t){var e=document.getElementById('st');e.className=c;e.textContent=t;}"
    "function esc(s){return s.replace(/[&<>\"']/g,function(c){return{'&':'&amp;','<':'&lt;','>':'&gt;','\"':'&quot;',\"'\":'&#39;'}[c];});}"
    "function pick(s,el){document.getElementById('ssid').value=s;"
    "document.querySelectorAll('.net').forEach(function(n){n.classList.remove('sel');});"
    "if(el)el.classList.add('sel');document.getElementById('pass').focus();}"
    "function scan(){var b=document.getElementById('scanBtn'),l=document.getElementById('list');"
    "b.disabled=true;l.textContent='Scanning nearby networks...';"
    "fetch('/api/wifi/scan').then(function(r){if(!r.ok)throw new Error('Busy');return r.json();}).then(function(a){"
    "var m={};a.forEach(function(x){if(x.ssid&&(!m[x.ssid]||x.rssi>m[x.ssid].rssi))m[x.ssid]=x;});"
    "var u=Object.values(m).sort(function(x,y){return y.rssi-x.rssi;});"
    "if(!u.length){l.textContent='No networks found. Tap Rescan.';return;}"
    "l.innerHTML='';u.forEach(function(x){var d=document.createElement('div');d.className='net';"
    "var s1=document.createElement('span');s1.textContent=(x.auth?'\\uD83D\\uDD12 ':'')+x.ssid;"
    "var s2=document.createElement('span');s2.className='sig';s2.textContent=x.rssi+' dBm';"
    "d.appendChild(s1);d.appendChild(s2);d.onclick=function(){pick(x.ssid,d);};l.appendChild(d);});"
    "}).catch(function(){l.textContent='Scan busy - tap Rescan.';}).finally(function(){b.disabled=false;});}"
    "var poller=null;"
    "function join(){var s=document.getElementById('ssid').value.trim(),p=document.getElementById('pass').value;"
    "if(!s){msg('err','Please enter or select a Wi-Fi network.');return;}"
    "var b=document.getElementById('goBtn');b.disabled=true;msg('info','Connecting to '+s+'...');"
    "fetch('/api/wifi',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({ssid:s,password:p})})"
    ".then(function(r){return r.json().then(function(d){return{ok:r.ok,d:d};});}).then(function(res){"
    "if(!res.ok){msg('err',res.d.error||'Failed to start connection');b.disabled=false;return;}"
    "var tries=0;if(poller)clearInterval(poller);"
    "poller=setInterval(function(){tries++;fetch('/api/wifi').then(function(r){return r.json();}).then(function(w){"
    "if(w.connected&&w.ip&&w.ip!=='0.0.0.0'){clearInterval(poller);b.disabled=false;"
    "var e=document.getElementById('st');e.className='ok';"
    "e.innerHTML='Connected to '+esc(w.ssid)+'!<br>IP: <strong>'+esc(w.ip)+'</strong> (saved to board)<br><a href=\"http://'+esc(w.ip)+'/\">Open http://'+esc(w.ip)+'/</a>';}"
    "else if(w.error&&tries>2){clearInterval(poller);b.disabled=false;msg('err','Failed: '+w.error);}"
    "else if(tries>=20){clearInterval(poller);b.disabled=false;msg('err','Timed out joining '+s+'. Check password and try again.');}"
    "}).catch(function(){});},1500);"
    "}).catch(function(){msg('err','Request failed - check connection to Apple2e-Q20K.');b.disabled=false;});}"
    "scan();"
    "</script></body></html>";

static esp_err_t setup_get_handler(httpd_req_t *req)
{
    httpd_resp_set_type(req, "text/html; charset=utf-8");
    httpd_resp_set_hdr(req, "Cache-Control", "no-store");
    httpd_resp_send(req, k_setup_html, HTTPD_RESP_USE_STRLEN);
    return ESP_OK;
}

/* Captive portal redirect while SoftAP is up: iOS (/hotspot-detect.html),
 * Android (/generate_204), Windows (/connecttest.txt) and unknown non-API URLs
 * redirect straight to http://192.168.4.1/setup so the Wi-Fi setup UI opens automatically. */
static esp_err_t captive_404_handler(httpd_req_t *req, httpd_err_code_t err)
{
    (void)err;
    if (wifi_ntp_ap_pass()[0] != '\0' && strncmp(req->uri, "/api/", 5) != 0) {
        httpd_resp_set_status(req, "302 Found");
        httpd_resp_set_hdr(req, "Location", "http://" COPPER_AP_IP "/setup");
        httpd_resp_set_hdr(req, "Cache-Control", "no-store");
        httpd_resp_send(req, NULL, 0);
        return ESP_OK;
    }
    httpd_resp_send_err(req, HTTPD_404_NOT_FOUND, "Not found");
    return ESP_FAIL;
}

esp_err_t a2_web_server_start(void)
{
    httpd_config_t config = HTTPD_DEFAULT_CONFIG();
    config.server_port = 80;
    config.ctrl_port = 32768;
    config.stack_size = 12288;
    config.max_uri_handlers = 48;
    config.uri_match_fn = httpd_uri_match_wildcard;
    config.max_open_sockets = 13; /* CONFIG_LWIP_MAX_SOCKETS less httpd's 3; the live socket holds one */
    config.lru_purge_enable = true; /* a browser's idle connections must not lock everyone else out */

    const esp_err_t err = httpd_start(&s_httpd, &config);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "httpd_start failed: %s (no web UI, no REST API)", esp_err_to_name(err));
        return err;
    }

    static const httpd_uri_t routes[] = {
        { .uri = "/",                  .method = HTTP_GET,    .handler = root_get_handler },
        { .uri = "/setup",             .method = HTTP_GET,    .handler = setup_get_handler },
        { .uri = "/retro",             .method = HTTP_GET,    .handler = retro_get_handler },
        { .uri = "/api/disks/upload",  .method = HTTP_POST,   .handler = disks_upload_post_handler },
        { .uri = "/api/splash",        .method = HTTP_POST,   .handler = splash_upload_post_handler },
        { .uri = "/api/update/rom",    .method = HTTP_POST,   .handler = update_rom_post_handler },
        { .uri = "/api/update/fpga",   .method = HTTP_POST,   .handler = update_fpga_post_handler },
        { .uri = "/api/update/ota",    .method = HTTP_POST,   .handler = update_ota_post_handler },
        { .uri = "/api/*",             .method = HTTP_OPTIONS, .handler = options_handler },
        /* last, so the specific routes above match first */
        { .uri = "/api/*",             .method = HTTP_GET,    .handler = api_http_handler },
        { .uri = "/api/*",             .method = HTTP_POST,   .handler = api_http_handler },
        { .uri = "/api/*",             .method = HTTP_DELETE, .handler = api_http_handler },
    };
    /* Before the routes: the /api wildcard GET route matches "/api/live", so
     * registered after it the WebSocket is refused as a duplicate. */
    a2_live_start(s_httpd);
    for (size_t i = 0; i < sizeof routes / sizeof routes[0]; i++) {
        const esp_err_t rerr = httpd_register_uri_handler(s_httpd, &routes[i]);
        if (rerr != ESP_OK) {
            ESP_LOGE(TAG, "register %s %s failed: %s", routes[i].method == HTTP_POST ? "POST" :
                     routes[i].method == HTTP_DELETE ? "DELETE" : "GET", routes[i].uri, esp_err_to_name(rerr));
        }
    }

    httpd_register_err_handler(s_httpd, HTTPD_404_NOT_FOUND, captive_404_handler);
    ESP_LOGI(TAG, "Apple //e Web & REST Server started on port 80");
    return ESP_OK;
}

/* Only from the SPI task, which owns the link. */
esp_err_t a2_spi_ddr_clear_dirty(int drive)
{
    uint8_t tx[SPI_FRAME_LEN] __attribute__((aligned(4))) = { Q2E_CMD_DDR_READ };
    uint8_t rx[SPI_FRAME_LEN] __attribute__((aligned(4)));
    spi_slave_transaction_t t = { .length = SPI_FRAME_LEN * 8, .tx_buffer = tx, .rx_buffer = rx };
    tx[1] = Q2E_DDR_RD_CLEAR_DIRTY | (drive ? Q2E_DDR_RD_DRIVE : 0);
    return spi_slave_transmit(SPI2_HOST, &t, SPI_XFER_TIMEOUT);
}

static volatile uint32_t s_woz_tx_fail_cnt = 0;
static volatile bool     s_chunk_busy = false;

void a2_spi_woz_tx_reset(void)
{
    s_woz_tx_fail_cnt = 0;
}

uint32_t a2_spi_woz_tx_failures(void)
{
    return s_woz_tx_fail_cnt;
}

void a2_spi_drain_queue(uint32_t timeout_ms)
{
    if (!s_input_queue) return;
    const int64_t deadline = esp_timer_get_time() + (int64_t)timeout_ms * 1000;
    while (uxQueueMessagesWaiting(s_input_queue) > 0 && esp_timer_get_time() < deadline) {
        vTaskDelay(1);
    }
    vTaskDelay(pdMS_TO_TICKS(10)); /* let the last dequeued frame finish SPI + DDR3 flush */
}

/* Only from the SPI task.  Slot 7's frames go straight out: the //e is frozen until
 * they arrive, and this task is the only one that empties s_input_queue, so queueing
 * them would hang if a floppy load had filled it. */
esp_err_t a2_spi_send_now(const uint8_t *data, size_t len)
{
    if (len > SPI_FRAME_LEN) return ESP_ERR_INVALID_SIZE;
    uint8_t tx[SPI_FRAME_LEN] __attribute__((aligned(4))) = { 0 };
    uint8_t rx[SPI_FRAME_LEN] __attribute__((aligned(4)));
    spi_slave_transaction_t t = { .length = SPI_FRAME_LEN * 8, .tx_buffer = tx, .rx_buffer = rx };

    /* If the previous frame reported that the FPGA's chunk buffer is still draining
     * into DDR3, send a poll frame first so we never overwrite spi_hd_buf mid-flush. */
    if (s_chunk_busy && len > 0 && (data[0] == Q2E_CMD_HD_CHUNK || data[0] == Q2E_CMD_WOZ_CHUNK)) {
        for (int wait = 0; wait < 50 && s_chunk_busy; wait++) {
            memset(tx, 0, sizeof tx);
            tx[0] = Q2E_CMD_POLL;
            esp_err_t r = spi_slave_transmit(SPI2_HOST, &t, SPI_XFER_TIMEOUT);
            if (r != ESP_OK) return r;
            if (rx[Q2E_TEL_OFF_MAGIC] == Q2E_SPI_MAGIC_BYTE) {
                s_chunk_busy = (rx[Q2E_TEL_OFF_FL_WR_BLK_HI] & Q2E_TEL_FLHI_CHUNK_BUSY) != 0;
            }
        }
    }

    memset(tx, 0, sizeof tx);
    memcpy(tx, data, len);
    for (int tries = 0; tries < 5; tries++) {
        esp_err_t r = spi_slave_transmit(SPI2_HOST, &t, SPI_XFER_TIMEOUT);
        if (r != ESP_OK) return r;
        if (rx[Q2E_TEL_OFF_MAGIC] == Q2E_SPI_MAGIC_BYTE) {
            s_chunk_busy = (rx[Q2E_TEL_OFF_FL_WR_BLK_HI] & Q2E_TEL_FLHI_CHUNK_BUSY) != 0;
            return ESP_OK;
        }
    }
    return ESP_ERR_INVALID_RESPONSE;
}

/* 16 words from a disk in DDR3 or the floppy dirty map.  What comes back
 * decides what is written over a user's file, so the same bytes must arrive
 * in two frames running. */
static esp_err_t spi_ddr_read_window(uint8_t flags, uint32_t word, uint8_t *dest32)
{
    uint8_t tx[SPI_FRAME_LEN] __attribute__((aligned(4))) = { Q2E_CMD_DDR_READ };
    uint8_t rx[SPI_FRAME_LEN] __attribute__((aligned(4)));
    uint8_t last[Q2E_DDR_READ_BYTES];
    spi_slave_transaction_t t = { .length = SPI_FRAME_LEN * 8, .tx_buffer = tx, .rx_buffer = rx };

    tx[1] = flags;
    tx[2] = word & 0xFF;
    tx[3] = (word >> 8) & 0xFF;
    tx[4] = (word >> 16) & 0xFF;
    esp_err_t r = spi_slave_transmit(SPI2_HOST, &t, SPI_XFER_TIMEOUT);
    if (r != ESP_OK) return r;

    memset(tx, 0, sizeof tx);
    bool have = false;
    for (int tries = 0; tries < 2000; tries++) {
        r = spi_slave_transmit(SPI2_HOST, &t, SPI_XFER_TIMEOUT);
        if (r != ESP_OK) return r;
        if (rx[Q2E_TEL_OFF_MAGIC] != Q2E_SPI_MAGIC_BYTE ||
            (rx[Q2E_TEL_OFF_DISK_FLAGS] & Q2E_TEL_FLAG_DDR_RD_BUSY)) {
            have = false;
            continue;
        }
        if (have && memcmp(last, &rx[Q2E_TEL_OFF_CAP_DATA], sizeof last) == 0) {
            memcpy(dest32, last, sizeof last);
            return ESP_OK;
        }
        memcpy(last, &rx[Q2E_TEL_OFF_CAP_DATA], sizeof last);
        have = true;
    }
    return ESP_ERR_TIMEOUT;
}

esp_err_t a2_spi_ddr_read(int drive, bool floppy, uint32_t word, uint8_t *dest32)
{
    return spi_ddr_read_window((drive ? Q2E_DDR_RD_DRIVE : 0) | (floppy ? Q2E_DDR_RD_FLOPPY : 0), word, dest32);
}

esp_err_t a2_spi_ddr_read_dirty_map(int drive, uint16_t word_off, uint8_t *dest32)
{
    return spi_ddr_read_window((drive ? Q2E_DDR_RD_DRIVE : 0) | Q2E_DDR_RD_DIRTY_MAP, word_off, dest32);
}

/* HDMI video setting (0x43).  Written by the console/API, read by the SPI task. */
static volatile uint8_t s_vcfg_wanted = 0;
static volatile uint8_t s_acfg_wanted = Q2E_ACFG_DEFAULT;
static volatile bool s_prn_has_data = false;

/* The last SPI frame the FPGA sent, for the console `frame` dump.  Kept for
 * valid magic and not, so a diagnostic image (cpu_min, sram_test) can be read
 * even though its bytes are not protocol telemetry. */
static uint8_t s_last_frame[SPI_FRAME_LEN];
static bool s_last_frame_seen = false;

bool a2_last_frame_get(uint8_t out[Q2E_SPI_FRAME_LEN])
{
    if (!out || !s_status_mux) return false;
    if (xSemaphoreTake(s_status_mux, pdMS_TO_TICKS(100)) != pdTRUE) return false;
    memcpy(out, s_last_frame, sizeof s_last_frame);
    const bool seen = s_last_frame_seen;
    xSemaphoreGive(s_status_mux);
    return seen;
}

void a2_video_set_wanted(uint8_t vcfg) { s_vcfg_wanted = vcfg; }
uint8_t a2_video_wanted(void) { return s_vcfg_wanted; }

void a2_audio_set_wanted(uint8_t acfg) { s_acfg_wanted = acfg & Q2E_ACFG_MASK; }
uint8_t a2_audio_wanted(void) { return s_acfg_wanted; }

/* CPU speed (0x49): bits 1..0 rate, bit 2 slow-while-the-drive-runs.  The echo
 * that comes back in telemetry byte 1 uses the same bit positions, so the two
 * are compared directly. */
static volatile uint8_t s_spd_wanted = Q2E_SPD_1M | Q2E_SPD_SLOW_DISK;

void a2_speed_set_wanted(uint8_t spd)
{
    s_spd_wanted = (uint8_t)((spd & Q2E_SPD_MASK) | (spd & Q2E_SPD_SLOW_DISK));
}
uint8_t a2_speed_wanted(void) { return s_spd_wanted; }

/* RamWorks III size (0x4A): bits 2..0 = Q2E_RAM_* (0=64KB..6=16MB). */
static volatile uint8_t s_ram_wanted = Q2E_RAM_16M;

void a2_ram_set_wanted(uint8_t ram)
{
    s_ram_wanted = (ram < Q2E_RAM_COUNT) ? ram : Q2E_RAM_16M;
}
uint8_t a2_ram_wanted(void) { return s_ram_wanted; }

/* Whether this SPI pass should carry {0x43, wanted} instead of a queued packet or
 * a poll.  The FPGA echoes what it holds in telemetry byte 10, so one rule covers
 * every way it can be reloaded and any lost frame: resend while the echo differs,
 * at once for a new value and then at most once a second.  Runs only in the SPI
 * task, which also owns s_status's telemetry fields. */
static bool vcfg_resend_due(void)
{
    static uint8_t sent_val = 0xFF;
    static int64_t sent_us  = 0;
    static bool    warned   = false;
    const uint8_t want = s_vcfg_wanted;

    if (!s_status.tel_valid) return false;
    if (!s_status.vcfg_present) {
        if (want != 0 && !warned) {
            ESP_LOGW(TAG, "FPGA image has no video register (0x43); HDMI stays Off");
            warned = true;
        }
        return false;
    }
    if (s_status.vcfg_echo == want) return false;
    const int64_t now = esp_timer_get_time();
    if (want != sent_val || now - sent_us >= 1000000) {
        sent_val = want;
        sent_us  = now;
        return true;
    }
    return false;
}

static bool acfg_resend_due(void)
{
    static uint8_t sent_val = 0xFF;
    static int64_t sent_us  = 0;
    const uint8_t want = s_acfg_wanted;

    if (!s_status.tel_valid || !s_status.acfg_present) return false;
    if (s_status.acfg_echo == want) return false;
    const int64_t now = esp_timer_get_time();
    if (want != sent_val || now - sent_us >= 1000000) {
        sent_val = want;
        sent_us  = now;
        return true;
    }
    return false;
}

static bool spd_resend_due(void)
{
    static uint8_t sent_val = 0xFF;
    static int64_t sent_us  = 0;
    static bool    warned   = false;
    const uint8_t want = s_spd_wanted;

    if (!s_status.tel_valid) return false;
    if (!s_status.spd_present) {
        /* An image without 0x49 runs at 1.023 MHz whatever we ask, so say it
         * once instead of resending into a register that does not exist. */
        if (want != (Q2E_SPD_1M | Q2E_SPD_SLOW_DISK) && !warned) {
            ESP_LOGW(TAG, "FPGA image has no CPU speed register (0x49); the machine stays at 1.023 MHz");
            warned = true;
        }
        return false;
    }
    if (s_status.spd_echo == want) return false;
    const int64_t now = esp_timer_get_time();
    if (want != sent_val || now - sent_us >= 1000000) {
        sent_val = want;
        sent_us  = now;
        return true;
    }
    return false;
}

static bool ram_resend_due(void)
{
    static uint8_t sent_val = 0xFF;
    static bool    was_valid = false;
    const uint8_t  want = s_ram_wanted;

    if (!s_status.tel_valid) {
        was_valid = false;
        return false;
    }
    if (!was_valid || want != sent_val) {
        was_valid = true;
        sent_val  = want;
        return true;
    }
    return false;
}

static void a2_spi_task(void *pvParameters)
{
    spi_link_slave_init(SPI_FRAME_LEN);

    uint8_t tx_buf[SPI_FRAME_LEN] = {0};
    uint8_t rx_buf[SPI_FRAME_LEN] = {0};

    spi_slave_transaction_t trans = {
        .length = SPI_FRAME_LEN * 8,
        .tx_buffer = tx_buf,
        .rx_buffer = rx_buf,
    };

    while (1) {
        bool trigger = false;
        if (s_vram_queue && xQueueReceive(s_vram_queue, &trigger, 0) == pdTRUE) {
            esp_err_t overall_err = ESP_OK;
            /* Snapshot the request: the waiter may time out, give the mutex back
             * and let another capture replace s_current_vram_req mid-pass. */
            const uint32_t gen = s_current_vram_req.gen;
            const bool aux = s_current_vram_req.aux;
            size_t remaining = s_current_vram_req.len;
            uint16_t cur_addr = s_current_vram_req.addr;
            uint8_t *cur_dest = s_vram_stage;
            /* One deadline for the whole capture, not one per 32-byte chunk: a
             * stalled FPGA used to keep this task (and every keystroke and disk
             * request behind it) for minutes. */
            const int64_t deadline = esp_timer_get_time() + 5000 * 1000;

            while (remaining > 0) {
                if (s_current_vram_req.gen != gen) {           /* replaced: the new one is queued */
                    overall_err = ESP_ERR_INVALID_STATE;
                    break;
                }
                if (s_current_vram_req.cancel || esp_timer_get_time() > deadline) {
                    overall_err = ESP_ERR_TIMEOUT;
                    break;
                }
                size_t chunk = (remaining > Q2E_DDR_READ_BYTES) ? Q2E_DDR_READ_BYTES : remaining;
                memset(tx_buf, 0, SPI_FRAME_LEN);
                tx_buf[0] = Q2E_CMD_VRAM_CAP; // CAPTURE CMD
                tx_buf[1] = cur_addr & 0xFF;
                tx_buf[2] = (cur_addr >> 8) & 0xFF;
                tx_buf[3] = aux ? 1 : 0;

                memset(rx_buf, 0, sizeof(rx_buf));
                esp_err_t r = spi_slave_transmit(SPI2_HOST, &trans, SPI_XFER_TIMEOUT);
                /* Wait for the capture-done toggle before reading the window, for
                 * main RAM too.  Main captures used to be read from the same frame
                 * and relied on the 32-byte capture finishing before the window
                 * bytes were shifted out; that is a race (a stale buffer shows the
                 * pre-boot RAM fill while the display is correct).  The DDR3 path
                 * already waited; this makes both deterministic.  Byte 13's bits 7
                 * and 6 are the request and done toggles: they match once done. */
                memset(tx_buf, 0, SPI_FRAME_LEN);
                /* An aux (DDR3) capture only starts in vertical blanking (cap_window in
                 * q2e.v), up to one 16.7 ms frame away: the old 100-poll limit was a
                 * few ms, so 80-column captures came back main-only at random. */
                const int64_t chunk_deadline = esp_timer_get_time() + 50 * 1000;
                int tries = 0;
                for (; r == ESP_OK; tries++) {
                    r = spi_slave_transmit(SPI2_HOST, &trans, SPI_XFER_TIMEOUT);
                    if (rx_buf[0] == Q2E_SPI_MAGIC_BYTE &&
                        !(((rx_buf[Q2E_TEL_OFF_CAP_DBG_FLAGS] >> 1) ^
                           rx_buf[Q2E_TEL_OFF_CAP_DBG_FLAGS]) & 0x40)) break;
                    if (s_current_vram_req.cancel || s_current_vram_req.gen != gen ||
                        esp_timer_get_time() > deadline) {
                        r = ESP_ERR_TIMEOUT;
                        break;
                    }
                    if (esp_timer_get_time() > chunk_deadline) r = ESP_ERR_TIMEOUT;
                }
                if (r == ESP_OK && rx_buf[0] == Q2E_SPI_MAGIC_BYTE) {
                    memcpy(cur_dest, &rx_buf[Q2E_TEL_OFF_CAP_DATA], chunk);
                    cur_addr += Q2E_DDR_READ_BYTES;
                    cur_dest += chunk;
                    remaining -= chunk;
                } else {
                    ESP_LOGW(TAG, "capture %s $%04X: %s after %d polls (magic %02X, flags %02X)",
                             aux ? "aux" : "main", cur_addr, esp_err_to_name(r), tries,
                             rx_buf[0], rx_buf[Q2E_TEL_OFF_CAP_DBG_FLAGS]);
                    overall_err = ESP_FAIL;
                    break;
                }
            }
            /* Publish only if the request is still ours; otherwise the new
             * waiter owns the semaphore and will be given it by its own pass. */
            if (s_current_vram_req.gen == gen) {
                s_current_vram_req.err = overall_err;
                xSemaphoreGive(s_vram_done_sem);
            }
            continue;
        }

        input_pkt_t pkt;
        bool has_pkt = false;
        bool sent_ssc_rx = false;
        bool sent_prn_read = false;
        bool reliable_raw = false;
        uint8_t disk_ctrl_pkt[8];

        if (vcfg_resend_due()) {
            memset(tx_buf, 0, SPI_FRAME_LEN);
            tx_buf[0] = Q2E_CMD_VIDEO_CFG;   // raw frame, as a2_send_raw_packet lays it out
            tx_buf[1] = s_vcfg_wanted;
        } else if (acfg_resend_due()) {
            memset(tx_buf, 0, SPI_FRAME_LEN);
            tx_buf[0] = Q2E_CMD_AUDIO_CFG;
            tx_buf[1] = s_acfg_wanted;
        } else if (spd_resend_due()) {
            memset(tx_buf, 0, SPI_FRAME_LEN);
            tx_buf[0] = Q2E_CMD_SPEED_CFG;
            tx_buf[1] = s_spd_wanted;
        } else if (ram_resend_due()) {
            memset(tx_buf, 0, SPI_FRAME_LEN);
            tx_buf[0] = Q2E_CMD_RAM_CFG;
            tx_buf[1] = s_ram_wanted;
        } else if (s_status.tel_valid && a2_disk_ctrl_resend_due(disk_ctrl_pkt)) {
            memset(tx_buf, 0, SPI_FRAME_LEN);
            memcpy(tx_buf, disk_ctrl_pkt, sizeof disk_ctrl_pkt);
            reliable_raw = true;
        } else if (xQueuePeek(s_input_queue, &pkt, 0) == pdTRUE &&
                   !(s_chunk_busy && pkt.raw && pkt.len > 0 &&
                     (pkt.payload[0] == Q2E_CMD_WOZ_CHUNK || pkt.payload[0] == Q2E_CMD_HD_CHUNK)) &&
                   xQueueReceive(s_input_queue, &pkt, 0) == pdTRUE) {
            /* Non-blocking dequeue: CONFIG_FREERTOS_HZ=100 (10 ms tick), and spi_slave_transmit()
             * already paces this loop to the FPGA's SPI frame cadence while polling SSC/telemetry. */
            has_pkt = true;
            if (pkt.raw) {
                memcpy(tx_buf, pkt.payload, pkt.len);
                if (pkt.len < SPI_FRAME_LEN) {
                    memset(&tx_buf[pkt.len], 0, SPI_FRAME_LEN - pkt.len);
                }
                reliable_raw = (pkt.len > 0 &&
                                (pkt.payload[0] == Q2E_CMD_WOZ_CHUNK || pkt.payload[0] == Q2E_CMD_DISK_CTRL));
            } else {
                uint8_t total = pkt.len;
                if (total > Q2E_CMD_KEY_MAX) total = Q2E_CMD_KEY_MAX;
                memcpy(&tx_buf[1], pkt.payload, total);
                /* Coalesce consecutive input packets into one SPI frame (up to Q2E_CMD_KEY_MAX). */
                input_pkt_t next;
                while (xQueuePeek(s_input_queue, &next, 0) == pdTRUE &&
                       !next.raw && total + next.len <= Q2E_CMD_KEY_MAX) {
                    if (xQueueReceive(s_input_queue, &next, 0) != pdTRUE) break;
                    memcpy(&tx_buf[1 + total], next.payload, next.len);
                    total += next.len;
                }
                tx_buf[0] = total;
                if (total < SPI_FRAME_LEN - 1) {
                    memset(&tx_buf[1 + total], 0, (SPI_FRAME_LEN - 1) - total);
                }
            }
        } else if (s_prn_has_data) {
            /* Grappler+ parallel printer FIFO has pending bytes */
            memset(tx_buf, 0, SPI_FRAME_LEN);
            tx_buf[0] = Q2E_CMD_PRN_READ;
            tx_buf[1] = 0x01;  /* lands read: copy FIFO chunk to window */
            sent_prn_read = true;
        } else if (s_status.ssc_present) {
            /* No queued packet: this is the Super Serial Card's poll slot.  A
             * modem-line change goes first (rare), then bytes for the card,
             * then the register read that keeps the DTR/baud image current.
             * The card answers its 0x61 in this same frame's window. */
            uint8_t lines = 0;
            size_t ssc_n = 0;
            /* Never two byte frames in a row: at baud code 0 (115200) the
             * modem always has bytes waiting, and the 0x61 read -- the
             * Apple's keystrokes, DTR and baud -- was never sent. */
            static bool ssc_last_tx;
            memset(tx_buf, 0, SPI_FRAME_LEN);
            if (ssc_modem_lines(&lines)) {
                tx_buf[0] = Q2E_CMD_SSC_LINE;
                tx_buf[1] = lines;
            } else if (!ssc_last_tx &&
                       (ssc_n = ssc_modem_take_tx(&tx_buf[2], Q2E_SSC_WIN_DATA_MAX)) > 0) {
                tx_buf[0] = Q2E_CMD_SSC_TX;
                tx_buf[1] = (uint8_t)ssc_n;
                ssc_last_tx = true;
            } else {
                tx_buf[0] = Q2E_CMD_SSC_RX;
                sent_ssc_rx = true;
                ssc_last_tx = false;
            }
        } else {
            /* No SSC in this profile: send a plain poll so ssc_tel_sel stays 0
             * and does not overwrite the debugger/capture telemetry window. */
            memset(tx_buf, 0, SPI_FRAME_LEN);
            tx_buf[0] = Q2E_CMD_POLL;
        }

        memset(rx_buf, 0, sizeof(rx_buf));

        esp_err_t ret = spi_slave_transmit(SPI2_HOST, &trans, SPI_XFER_TIMEOUT);
        if (reliable_raw) {
            for (int tries = 1; tries < 5 && (ret != ESP_OK || rx_buf[Q2E_TEL_OFF_MAGIC] != Q2E_SPI_MAGIC_BYTE); tries++) {
                memset(rx_buf, 0, sizeof(rx_buf));
                ret = spi_slave_transmit(SPI2_HOST, &trans, SPI_XFER_TIMEOUT);
            }
            if ((ret != ESP_OK || rx_buf[Q2E_TEL_OFF_MAGIC] != Q2E_SPI_MAGIC_BYTE) &&
                tx_buf[0] == Q2E_CMD_WOZ_CHUNK) {
                s_woz_tx_fail_cnt++;
            }
        }
        if (ret == ESP_OK) {
            /* Snapshot every frame before the magic check, so diagnostic
             * images whose bytes are not protocol telemetry still dump. */
            const bool tel_valid = (rx_buf[Q2E_TEL_OFF_MAGIC] == Q2E_SPI_MAGIC_BYTE);
            if (tel_valid) {
                s_chunk_busy = (rx_buf[Q2E_TEL_OFF_FL_WR_BLK_HI] & Q2E_TEL_FLHI_CHUNK_BUSY) != 0;
            }
            if (xSemaphoreTake(s_status_mux, portMAX_DELAY) == pdTRUE) {
                memcpy(s_last_frame, rx_buf, sizeof s_last_frame);
                s_last_frame_seen = true;
                if (tel_valid) {
                    s_status.kbd_strobe = (rx_buf[Q2E_TEL_OFF_STATUS] & Q2E_TEL_ST_KBD_STROBE) != 0;
                    s_status.akd        = (rx_buf[Q2E_TEL_OFF_STATUS] & Q2E_TEL_ST_AKD) != 0;
                    s_status.resb       = (rx_buf[Q2E_TEL_OFF_STATUS] & Q2E_TEL_ST_RESB) != 0;
                    s_status.phi2       = (rx_buf[Q2E_TEL_OFF_STATUS] & Q2E_TEL_ST_PHI2) != 0;
                    s_status.spd_present = (rx_buf[Q2E_TEL_OFF_STATUS] & Q2E_TEL_ST_SPD_PRESENT) != 0;
                    s_status.spd_echo    = rx_buf[Q2E_TEL_OFF_STATUS] &
                                           (Q2E_TEL_ST_SPD_MASK | Q2E_TEL_ST_SLOW_DISK);
                    s_status.last_key   = rx_buf[Q2E_TEL_OFF_LAST_KEY];
                    s_status.video_mode = rx_buf[Q2E_TEL_OFF_VIDEO_MODE];
                    s_status.ddr_ready  = (rx_buf[Q2E_TEL_OFF_SYS_FLAGS] & Q2E_TEL_SYS_DDR_READY) != 0;
                    s_status.vcfg_present = (rx_buf[Q2E_TEL_OFF_SYS_FLAGS] & Q2E_TEL_SYS_VCFG_PRESENT) != 0;
                    s_status.vcfg_echo    = rx_buf[Q2E_TEL_OFF_SYS_FLAGS] & Q2E_TEL_SYS_VCFG_MASK;
                    s_status.acfg_present = (rx_buf[Q2E_TEL_OFF_DSK_DBG_FLAGS] & Q2E_TEL_DSKF_ACFG_PRESENT) != 0;
                    s_status.acfg_echo    = rx_buf[Q2E_TEL_OFF_DSK_DBG_FLAGS] & Q2E_TEL_DSKF_ACFG_MASK;
                    if (rx_buf[Q2E_TEL_OFF_FL_WR_BLK_HI] & Q2E_TEL_FLHI_HDMI_AUDIO_PRESENT) {
                        if (rx_buf[Q2E_TEL_OFF_FL_WR_BLK_HI] & Q2E_TEL_FLHI_HDMI_AUDIO)
                            s_status.acfg_echo |= Q2E_ACFG_HDMI_AUDIO;
                    } else {
                        /* Older FPGA without acfg[2]: match wanted bit 2 to avoid resending 0x48. */
                        s_status.acfg_echo |= (s_acfg_wanted & Q2E_ACFG_HDMI_AUDIO);
                    }
                    s_status.ssc_present  = (rx_buf[Q2E_TEL_OFF_CAP_DBG_FLAGS] & Q2E_TEL_CAPF_SSC_PRESENT) != 0;
                    s_status.ssc_tx       = (rx_buf[Q2E_TEL_OFF_CAP_DBG_FLAGS] & Q2E_TEL_CAPF_SSC_TX) != 0;
                    s_status.ssc_attn     = (rx_buf[Q2E_TEL_OFF_CAP_DBG_FLAGS] & Q2E_TEL_CAPF_SSC_ATTN) != 0;
                    s_status.rw_bank      = (rx_buf[Q2E_TEL_OFF_MEM_STAT] >> 1) & 0x0F;
                    /* Which image is on the other end, so a firmware/bitstream
                     * mismatch can be named instead of looking like a fault.
                     * proto_rev is 1 when the image carries these fields at all. */
                    s_status.proto_rev       = (rx_buf[Q2E_TEL_OFF_SYS_FLAGS] & Q2E_TEL_SYS_VERSIONED) ? 1 : 0;
                    s_status.image_developer = (rx_buf[Q2E_TEL_OFF_DISK_FLAGS] & Q2E_TEL_FLAG_IMAGE_DEVELOPER) != 0;
                    s_status.fb_present      = (rx_buf[Q2E_TEL_OFF_DISK_FLAGS] & Q2E_TEL_FLAG_FB_PRESENT) != 0;
                    s_status.tel_valid    = true;
                }
                xSemaphoreGive(s_status_mux);
            }
            if (tel_valid) {
                uint8_t dsk_head = rx_buf[Q2E_TEL_OFF_DSK_HEAD];
                uint8_t fl_flags = rx_buf[Q2E_TEL_OFF_DISK_FLAGS];
                uint16_t wb_blk = rx_buf[Q2E_TEL_OFF_HD_RB_BLK_LO] | ((uint16_t)rx_buf[Q2E_TEL_OFF_HD_RB_BLK_HI] << 8);
                rtc_service_telemetry(rx_buf);
                a2_disk_service_telemetry(fl_flags, wb_blk, dsk_head,
                                          rx_buf[Q2E_TEL_OFF_DSK_DBG_FLAGS],
                                          rx_buf[Q2E_TEL_OFF_DSK_DBG_TIDX],
                                          (rx_buf[Q2E_TEL_OFF_FL_WR_BLK_HI] & Q2E_TEL_FL_DIRTY_MAP) != 0);
                s_prn_has_data = (rx_buf[Q2E_TEL_OFF_DSK_DBG_FLAGS] & Q2E_TEL_DSKF_PRN_DATA) != 0;

                if (sent_prn_read) {
                    const uint8_t *w = &rx_buf[Q2E_TEL_OFF_CAP_DATA_START];
                    uint8_t cnt = w[0];
                    if (cnt > Q2E_PRN_WIN_DATA_MAX) cnt = Q2E_PRN_WIN_DATA_MAX;
                    if (cnt > 0) {
                        printer_put_bytes(&w[1], cnt);
                    }
                }

                /* The Super Serial Card's answer rides the capture window in
                 * the same frame that sent 0x61: count, status, command,
                 * control, then the bytes the Apple wrote. */
                if (sent_ssc_rx && (rx_buf[Q2E_TEL_OFF_CAP_DBG_FLAGS] & Q2E_TEL_CAPF_SSC_PRESENT)) {
                    const uint8_t *w = &rx_buf[Q2E_TEL_OFF_CAP_DATA_START];
                    ssc_modem_card_regs(w[Q2E_SSC_WIN_STATUS], w[Q2E_SSC_WIN_CMD], w[Q2E_SSC_WIN_CTRL]);
                    uint8_t cnt = w[Q2E_SSC_WIN_COUNT];
                    if (cnt > Q2E_SSC_WIN_DATA_MAX) cnt = Q2E_SSC_WIN_DATA_MAX;
                    for (uint8_t i = 0; i < cnt; i++) ssc_modem_card_rx(w[Q2E_SSC_WIN_DATA + i]);
                }
            }
        }

        if (has_pkt && !pkt.raw) {
            taskYIELD();
        }
    }
}

esp_err_t a2_web_input_start(void)
{
    s_input_queue = xQueueCreate(32, sizeof(input_pkt_t));
    if (!s_input_queue) return ESP_ERR_NO_MEM;

    s_status_mux = xSemaphoreCreateMutex();
    if (!s_status_mux) return ESP_ERR_NO_MEM;

    s_vram_queue = xQueueCreate(1, sizeof(bool));
    if (!s_vram_queue) return ESP_ERR_NO_MEM;

    s_vram_mutex = xSemaphoreCreateMutex();
    if (!s_vram_mutex) return ESP_ERR_NO_MEM;

    s_vram_done_sem = xSemaphoreCreateBinary();
    if (!s_vram_done_sem) return ESP_ERR_NO_MEM;

    /* The typing queue and its mutex: see the typing section below. */
    s_type_mux = xSemaphoreCreateMutex();
    if (!s_type_mux) return ESP_ERR_NO_MEM;
    s_type_q = xQueueCreate(2, A2_TYPE_MAX);
    if (!s_type_q) return ESP_ERR_NO_MEM;
    if (xTaskCreate(type_task, "a2_type", 3072, NULL, 4, NULL) != pdPASS) return ESP_FAIL;

    /* The deferred-work queue: one worker, so two mounts cannot interleave and a
     * client that asked for ?async=1 is not fighting the httpd task for the
     * disk stack. */
    s_job_q = xQueueCreate(A2_JOB_SLOTS, sizeof(int));
    if (!s_job_q) return ESP_ERR_NO_MEM;
    if (xTaskCreate(job_task, "a2_job", 6144, NULL, 4, NULL) != pdPASS) return ESP_FAIL;

    /* Core 1: the SPI link is a hard-real-time slave (the FPGA clocks it) and
     * was previously free to migrate onto the core Wi-Fi, lwIP and the HTTP
     * server share.  The default affinity is "any core". */
    BaseType_t ret = xTaskCreatePinnedToCore(a2_spi_task, "a2_spi", 8192, NULL, 5, NULL, 1);
    if (ret != pdPASS) return ESP_FAIL;

    return ESP_OK;
}

/* ---- input enqueue helpers ----
 *
 * Everything the //e sees as a keystroke goes through enqueue_*().  The public
 * a2_send_*() wrappers take the typing mutex first, so a key sent while a string
 * is being typed lands after it; the typing task itself calls the enqueue_*
 * forms directly, because it already holds that mutex. */
static esp_err_t enqueue_key(uint8_t ascii, uint8_t buttons)
{
    if (!s_input_queue) return ESP_ERR_INVALID_STATE;
    input_pkt_t pkt;
    pkt.raw = false;
    pkt.len = 3;
    pkt.payload[0] = Q2E_PKT_LEADER_KEY;
    pkt.payload[1] = ascii & 0x7F;
    pkt.payload[2] = buttons & Q2E_PKT_BTN_MASK;
    return xQueueSend(s_input_queue, &pkt, pdMS_TO_TICKS(100)) == pdTRUE ? ESP_OK : ESP_ERR_TIMEOUT;
}

static esp_err_t enqueue_keys_up(void)
{
    if (!s_input_queue) return ESP_ERR_INVALID_STATE;
    input_pkt_t pkt;
    pkt.raw = false;
    pkt.len = 2;
    pkt.payload[0] = Q2E_PKT_LEADER_SPECIAL;
    pkt.payload[1] = Q2E_PKT_SPECIAL_KEYS_UP;
    return xQueueSend(s_input_queue, &pkt, pdMS_TO_TICKS(100)) == pdTRUE ? ESP_OK : ESP_ERR_TIMEOUT;
}

static esp_err_t enqueue_reset(bool down, uint8_t buttons)
{
    if (!s_input_queue) return ESP_ERR_INVALID_STATE;
    input_pkt_t pkt;
    pkt.raw = false;
    pkt.len = 3;
    pkt.payload[0] = Q2E_PKT_LEADER_SPECIAL;
    pkt.payload[1] = Q2E_PKT_SPECIAL_RESET;
    pkt.payload[2] = (down ? Q2E_PKT_RESET_HELD : 0x00) | (buttons & Q2E_PKT_BTN_MASK);
    return xQueueSend(s_input_queue, &pkt, pdMS_TO_TICKS(100)) == pdTRUE ? ESP_OK : ESP_ERR_TIMEOUT;
}

static void type_lock(void)   { if (s_type_mux) xSemaphoreTake(s_type_mux, portMAX_DELAY); }
static void type_unlock(void) { if (s_type_mux) xSemaphoreGive(s_type_mux); }

/* Central PB0..PB2 and mouse-button arbitrator: each source (USB, Web, REST API)
 * owns its own button bits and we OR them so one source cannot clear another's held button. */
static portMUX_TYPE s_btn_mux = portMUX_INITIALIZER_UNLOCKED;
static uint8_t      s_src_buttons[A2_INPUT_SRC_COUNT];
static uint8_t      s_src_mouse_buttons[A2_INPUT_SRC_COUNT];

static uint8_t merge_buttons(a2_input_src_t src, uint8_t buttons)
{
    uint8_t merged = 0;
    taskENTER_CRITICAL(&s_btn_mux);
    if ((unsigned)src < A2_INPUT_SRC_COUNT) {
        s_src_buttons[src] = buttons & Q2E_PKT_BTN_MASK;
    }
    for (int i = 0; i < A2_INPUT_SRC_COUNT; i++) merged |= s_src_buttons[i];
    taskEXIT_CRITICAL(&s_btn_mux);
    return merged & Q2E_PKT_BTN_MASK;
}

static uint8_t merge_mouse_buttons(a2_input_src_t src, uint8_t buttons)
{
    uint8_t merged = 0;
    taskENTER_CRITICAL(&s_btn_mux);
    if ((unsigned)src < A2_INPUT_SRC_COUNT) {
        s_src_mouse_buttons[src] = buttons & Q2E_PKT_MOUSE_BTN_MASK;
    }
    for (int i = 0; i < A2_INPUT_SRC_COUNT; i++) merged |= s_src_mouse_buttons[i];
    taskEXIT_CRITICAL(&s_btn_mux);
    return merged & Q2E_PKT_MOUSE_BTN_MASK;
}

static uint8_t current_merged_buttons(void)
{
    uint8_t merged = 0;
    taskENTER_CRITICAL(&s_btn_mux);
    for (int i = 0; i < A2_INPUT_SRC_COUNT; i++) merged |= s_src_buttons[i];
    taskEXIT_CRITICAL(&s_btn_mux);
    return merged & Q2E_PKT_BTN_MASK;
}

esp_err_t a2_send_key_from(a2_input_src_t src, uint8_t ascii, uint8_t buttons)
{
    const uint8_t merged = merge_buttons(src, buttons);
    type_lock();
    const esp_err_t e = enqueue_key(ascii, merged);
    type_unlock();
    return e;
}

esp_err_t a2_send_key(uint8_t ascii, uint8_t buttons)
{
    return a2_send_key_from(A2_INPUT_SRC_API, ascii, buttons);
}

esp_err_t a2_send_keys_up(void)
{
    type_lock();
    const esp_err_t e = enqueue_keys_up();
    type_unlock();
    return e;
}

esp_err_t a2_send_reset_from(a2_input_src_t src, bool down, uint8_t buttons)
{
    const uint8_t merged = merge_buttons(src, buttons);
    type_lock();
    const esp_err_t e = enqueue_reset(down, merged);
    type_unlock();
    return e;
}

esp_err_t a2_send_reset(bool down, uint8_t buttons)
{
    return a2_send_reset_from(A2_INPUT_SRC_API, down, buttons);
}

static esp_err_t enqueue_input_pkt(const uint8_t *data, uint8_t len)
{
    if (!s_input_queue) return ESP_ERR_INVALID_STATE;
    if (len == 0 || len > Q2E_CMD_KEY_MAX) return ESP_ERR_INVALID_SIZE;
    input_pkt_t pkt;
    pkt.raw = false;
    pkt.len = len;
    memcpy(pkt.payload, data, len);
    return xQueueSend(s_input_queue, &pkt, pdMS_TO_TICKS(100)) == pdTRUE ? ESP_OK : ESP_ERR_TIMEOUT;
}

/* Gamepad and mouse do not touch the keyboard strobe, so they never block on type_lock(). */
esp_err_t a2_send_gamepad_from(a2_input_src_t src, uint8_t buttons, uint8_t pdl0, uint8_t pdl1)
{
    const uint8_t merged = merge_buttons(src, buttons);
    const uint8_t pkt[5] = {
        Q2E_PKT_LEADER_SPECIAL,
        Q2E_PKT_SPECIAL_GAMEPAD,
        merged,
        pdl0,
        pdl1
    };
    return enqueue_input_pkt(pkt, sizeof(pkt));
}

esp_err_t a2_send_gamepad(uint8_t buttons, uint8_t pdl0, uint8_t pdl1)
{
    return a2_send_gamepad_from(A2_INPUT_SRC_API, buttons, pdl0, pdl1);
}

esp_err_t a2_send_mouse_from(a2_input_src_t src, uint8_t buttons, int8_t dx, int8_t dy)
{
    const uint8_t merged = merge_mouse_buttons(src, buttons);
    const uint8_t pkt[5] = {
        Q2E_PKT_LEADER_SPECIAL,
        Q2E_PKT_SPECIAL_MOUSE,
        merged,
        (uint8_t)dx,
        (uint8_t)dy
    };
    return enqueue_input_pkt(pkt, sizeof(pkt));
}

esp_err_t a2_send_mouse(uint8_t buttons, int8_t dx, int8_t dy)
{
    return a2_send_mouse_from(A2_INPUT_SRC_API, buttons, dx, dy);
}

esp_err_t a2_send_raw_packet(const uint8_t *data, size_t len)
{
    if (!s_input_queue) return ESP_ERR_INVALID_STATE;
    if (len > SPI_FRAME_LEN) return ESP_ERR_INVALID_SIZE;
    input_pkt_t pkt;
    pkt.raw = true;
    pkt.len = (uint8_t)len;
    memcpy(pkt.payload, data, len);
    return xQueueSend(s_input_queue, &pkt, pdMS_TO_TICKS(100)) == pdTRUE ? ESP_OK : ESP_ERR_TIMEOUT;
}

/* ---- typing ----
 * A typed string is paced at 60 ms a character, which the //e's keyboard strobe
 * needs.  Doing that in the caller blocked the esp_http_server task for seconds
 * per request, and it has exactly one: a 128-character POST /api/input stalled
 * every other route.  The string goes on a queue and a private task types it, so
 * the route answers at once. */
static void type_task(void *arg)
{
    for (;;) {
        if (xQueueReceive(s_type_q, s_type_buf, portMAX_DELAY) != pdTRUE) continue;
        type_lock();
        ESP_LOGI(TAG, "Typing string: \"%s\"", s_type_buf);
        for (size_t i = 0; s_type_buf[i] != '\0'; i++) {
            uint8_t c = (uint8_t)s_type_buf[i];
            if (c == '\n') c = '\r';
            enqueue_key(c, current_merged_buttons());
            /* Wait until the //e clears the strobe (10 ms floor, 60 ms ceiling).
             * Use wall-clock time + 1-tick delay: CONFIG_FREERTOS_HZ=100 (10 ms/tick),
             * so pdMS_TO_TICKS(5) would evaluate to 0 and spin out in <0.1 ms. */
            const int64_t deadline = esp_timer_get_time() + 60000;
            vTaskDelay(1);
            while (esp_timer_get_time() < deadline) {
                a2_status_t st;
                a2_get_status(&st);
                if (st.tel_valid && !st.kbd_strobe) break;
                vTaskDelay(1);
            }
        }
        enqueue_keys_up();
        vTaskDelay(pdMS_TO_TICKS(20));
        type_unlock();
    }
}

esp_err_t a2_type_string(const char *str)
{
    if (!str) return ESP_ERR_INVALID_ARG;
    if (!s_type_q) return ESP_ERR_INVALID_STATE;
    const size_t n = strlen(str);
    if (n >= A2_TYPE_MAX) return ESP_ERR_INVALID_SIZE;
    if (n == 0) return ESP_OK;
    char buf[A2_TYPE_MAX] = {0};
    memcpy(buf, str, n);
    /* Two strings deep: a second queues behind the first, and a third caller is
     * better told so than silently dropped. */
    return xQueueSend(s_type_q, buf, pdMS_TO_TICKS(100)) == pdTRUE ? ESP_OK : ESP_ERR_TIMEOUT;
}

/* Copper's boot handshake (Q2E_CMD_SYS_RUN, b1 bit 0).  The FPGA holds the CPU
 * from configuration until the run, and clears the //e's warm-start vector
 * ($03F2-$03F4) before releasing it, so the release is a genuine cold start.
 * It has an 18.7 s failsafe if nothing answers. */
static esp_err_t sys_run(bool run)
{
    /* A blank system ROM: no caller may release the CPU into it (a2_disk_boot
     * already refuses; this covers the console, the presets and the API). */
    if (run && a2_rom_fatal()) {
        ESP_LOGE(TAG, "ROM error: the CPU stays held");
        return ESP_ERR_INVALID_STATE;
    }
    /* The frame carries no ack, so read the answer from telemetry's RESB and
     * send again if it did not land.  Both requests are idempotent in the FPGA.
     * A lost hold used to mount disks under a running CPU and skip the cold
     * start; a lost release waited on the reload watchdog. */
    const uint8_t pkt[2] = { Q2E_CMD_SYS_RUN, run ? 1 : 0 };
    esp_err_t err = ESP_FAIL;
    for (int attempt = 0; attempt < 3; attempt++) {
        err = a2_send_raw_packet(pkt, sizeof pkt);
        for (int i = 0; err == ESP_OK && i < 30; i++) {
            a2_status_t st;
            a2_get_status(&st);
            if (st.tel_valid && st.resb == run) return ESP_OK;
            vTaskDelay(pdMS_TO_TICKS(10));
        }
    }
    /* Not an error by itself: no telemetry (FPGA not configured, another image),
     * or RESB is low for another reason (SW_RESET held, DDR3 not ready). */
    ESP_LOGW(TAG, "CPU %s not confirmed by telemetry (%s)", run ? "release" : "hold", esp_err_to_name(err));
    return err;
}

esp_err_t a2_sys_hold(void)
{
    return sys_run(false);
}

esp_err_t a2_sys_run(void)
{
    return sys_run(true);
}

/* The //e's autoboot: hold through the FPGA handshake (which clears the
 * warm-start vector), then release.  Open Apple plays no part here -- a real
 * //e decides cold vs warm in ROM from $03F2-$03F4, not from a button, so the
 * old "Open Apple held" comment described something that never worked.  The
 * whole pulse holds the typing mutex, so no keystroke can land inside it. */
esp_err_t a2_reset_cold(void)
{
    type_lock();
    esp_err_t err = sys_run(false);
    vTaskDelay(pdMS_TO_TICKS(100));
    if (sys_run(true) != ESP_OK) err = ESP_FAIL;
    type_unlock();
    return err;
}

esp_err_t a2_reset_warm(void)
{
    type_lock();
    const esp_err_t err = enqueue_reset(true, current_merged_buttons());
    vTaskDelay(pdMS_TO_TICKS(100));
    const esp_err_t up = enqueue_reset(false, current_merged_buttons());
    type_unlock();
    return up == ESP_OK ? err : ESP_FAIL;
}

const char *a2_video_mode_name(uint8_t vm)
{
    const bool text = vm & Q2E_TEL_VID_TEXT, hires = vm & Q2E_TEL_VID_HIRES;
    const bool col80 = vm & Q2E_TEL_VID_COL80, dhires = vm & Q2E_TEL_VID_DHIRES;
    if (text)  return col80 ? "TEXT 80-COL" : "TEXT 40-COL";
    if (hires) return dhires ? "DOUBLE HI-RES (560x192)" : "HI-RES (280x192)";
    return dhires ? "DOUBLE LO-RES (80x48)" : "LO-RES (40x48)";
}

int a2_video_mode_width(uint8_t vm)
{
    const bool text = vm & Q2E_TEL_VID_TEXT, hires = vm & Q2E_TEL_VID_HIRES;
    const bool col80 = vm & Q2E_TEL_VID_COL80, dhires = vm & Q2E_TEL_VID_DHIRES;
    if (text)  return col80 ? 80 : 40;
    if (hires) return dhires ? 560 : 280;
    return dhires ? 80 : 40;
}

void a2_get_status(a2_status_t *out)
{
    if (!out) return;
    /* Default before the lock: a caller that cannot get it within 50 ms must
     * still read defined values, not whatever was on its stack. */
    memset(out, 0, sizeof *out);
    if (s_status_mux && xSemaphoreTake(s_status_mux, pdMS_TO_TICKS(50)) == pdTRUE) {
        *out = s_status;
        xSemaphoreGive(s_status_mux);
    }
}

static bool ram_window(uint16_t a)
{
    /* The two display windows the FPGA can fetch into the capture buffer. */
    return (a >= 0x0400 && a < 0x0C00) || (a >= 0x2000 && a < 0x6000);
}

static esp_err_t read_ram(uint16_t addr, bool aux, uint8_t *dest, size_t len)
{
    if (!s_vram_mutex || !dest || len == 0) return ESP_ERR_INVALID_ARG;
    /* The FPGA's capture address is 16 bits, so a run that wraps would silently
     * read from the wrong place.  The staging buffer bounds the length. */
    if ((uint32_t)addr + len > 0x10000u) return ESP_ERR_INVALID_ARG;
    if (len > VRAM_STAGE_BYTES) return ESP_ERR_INVALID_SIZE;
    /* A live capture only reaches the main display windows and the DDR3 aux
     * windows.  Aux RAM outside them is U11 now, which the FPGA cannot read
     * while the CPU owns the address pins (use a halted DBG_PEEK). */
    if (aux && !ram_window(addr)) return ESP_ERR_NOT_SUPPORTED;
    if (xSemaphoreTake(s_vram_mutex, pdMS_TO_TICKS(5000)) != pdTRUE) {
        return ESP_ERR_TIMEOUT;
    }

    /* Drop any completion an abandoned request left behind, or this one would
     * return before its data had been captured. */
    while (xSemaphoreTake(s_vram_done_sem, 0) == pdTRUE) { }

    s_current_vram_req.addr   = addr;
    s_current_vram_req.aux    = aux;
    s_current_vram_req.len    = len;
    s_current_vram_req.err    = ESP_FAIL;
    s_current_vram_req.gen++;
    __atomic_store_n(&s_current_vram_req.cancel, false, __ATOMIC_RELEASE);

    bool trigger = true;
    if (xQueueSend(s_vram_queue, &trigger, pdMS_TO_TICKS(1000)) != pdTRUE) {
        xSemaphoreGive(s_vram_mutex);
        return ESP_ERR_TIMEOUT;
    }

    if (xSemaphoreTake(s_vram_done_sem, pdMS_TO_TICKS(6000)) != pdTRUE) {
        /* Let the SPI task stop at its next chunk instead of grinding through a
         * dead FPGA, and leave its buffer alone: ours is only the staging one. */
        s_current_vram_req.cancel = true;
        xSemaphoreGive(s_vram_mutex);
        return ESP_ERR_TIMEOUT;
    }

    esp_err_t res = s_current_vram_req.err;
    if (res == ESP_OK) memcpy(dest, s_vram_stage, len);
    xSemaphoreGive(s_vram_mutex);
    return res;
}

esp_err_t a2_read_vram(uint16_t addr, uint8_t *dest, size_t len)
{
    return read_ram(addr, false, dest, len);
}

esp_err_t a2_read_aux(uint16_t addr, uint8_t *dest, size_t len)
{
    return read_ram(addr, true, dest, len);
}
