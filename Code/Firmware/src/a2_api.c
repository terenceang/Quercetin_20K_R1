/*
 * a2_api.c - see a2_api.h.
 */
#include "a2_api.h"

#include <ctype.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdio-bufio.h>
#include <stdlib.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>
#include <dirent.h>
#include <errno.h>
#include <sys/stat.h>
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "esp_http_server.h"
#include "esp_netif.h"
#include "esp_psram.h"
#include "esp_system.h"
#include "esp_wifi.h"
#include "a2_disk.h"
#include "splash_store.h"
#include "a2_web_input.h"
#include "board_cfg.h"
#include "rtc_test.h"
#include "wifi_ntp.h"
#include "boards_pins.h"
#include "fw_version.h"
#include "copper_log.h"
#include "copper_defaults.h"
#include "q2e_protocol.h"
#include "q2e_video.h"
#include "ssc_modem.h"
#include "q2e_cards_cfg.h"
#include "a2_rom.h"
#include "printer.h"
#include "usb_host.h"

/* Largest slice of a disk image one /api/disks/file request may ask for (and
 * the default when "len" is absent). */
#define FILE_CHUNK_MAX 32768

static const char *jbool(bool b)
{
    return b ? "true" : "false";
}

static void reply(a2_api_resp_t *r, int status, const char *type, const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    const int n = vsnprintf(r->text, sizeof r->text, fmt, ap);
    va_end(ap);
    r->status = status;
    r->type = type;
    r->data = (const uint8_t *)r->text;
    r->len = (n < 0) ? 0 : ((size_t)n < sizeof r->text ? (size_t)n : sizeof r->text - 1);
}

#define JSON "application/json"

static void bad(a2_api_resp_t *r, int status, const char *message);
static FILE *out_begin(a2_api_resp_t *r);
static void out_end(a2_api_resp_t *r, FILE *m);
static void out_str(FILE *m, const char *s);

static void api_status(const a2_api_req_t *req, a2_api_resp_t *r)
{
    a2_status_t s;
    a2_get_status(&s);
    uint32_t jid = 0;
    int jstate = 0, jstatus = 0;
    a2_job_last(&jid, &jstate, &jstatus);
    reply(r, 200, JSON,
          "{\"resb\":%s,\"phi2\":%s,\"kbd_strobe\":%s,\"akd\":%s,\"last_key\":%d,\"video_mode\":%d,"
          "\"pll\":%s,\"ramworks\":%u,\"fw\":\"%s\",\"proto\":%u,\"image\":\"%s\","
          "\"job\":{\"id\":%u,\"state\":\"%s\",\"status\":%d}}",
          jbool(s.resb), jbool(s.phi2), jbool(s.kbd_strobe), jbool(s.akd), s.last_key, s.video_mode,
          jbool(s.ddr_ready), s.rw_bank, FW_VERSION,
          s.proto_rev, s.proto_rev ? (s.image_developer ? "q2e_developer" : "q2e") : "unknown",
          (unsigned)jid, jstate == 1 ? "running" : jstate == 2 ? "done" : "none", jstatus);
}

static void api_screen(const a2_api_req_t *req, a2_api_resp_t *r)
{
    a2_status_t s;
    a2_get_status(&s);
    const uint8_t vm = s.video_mode;
    const bool text = vm & Q2E_TEL_VID_TEXT;

    reply(r, 200, JSON,
          "{\"raw_mode\":%u,\"mode_name\":\"%s\",\"is_text\":%s,\"is_mixed\":%s,\"page\":%d,"
          "\"is_hires\":%s,\"is_80col\":%s,\"is_dhires\":%s,\"alt_char\":%s,\"store80\":%s,"
          "\"width\":%d,\"height\":%d,\"ddr_ready\":%s}",
          (unsigned)vm, a2_video_mode_name(vm), jbool(text), jbool(vm & Q2E_TEL_VID_MIXED),
          (vm & Q2E_TEL_VID_PAGE2) ? 2 : 1,
          jbool(vm & Q2E_TEL_VID_HIRES), jbool(vm & Q2E_TEL_VID_COL80),
          jbool(vm & Q2E_TEL_VID_DHIRES), jbool(vm & Q2E_TEL_VID_ALTCHAR),
          jbool(vm & Q2E_TEL_VID_80STORE), a2_video_mode_width(vm), text ? 24 : 192,
          jbool(s.ddr_ready));
}

/* GET /api/screen/capture?dest=stream|sd|stream,sd (default stream); only sd touches the card.
 * hdmi=1 renders with the HDMI Color TV filter when that video setting is on (the default capture is
 * always the sharp decode, whatever HDMI is set to). */
static void api_capture(const a2_api_req_t *req, a2_api_resp_t *r)
{
    char dest[16] = "stream";
    if (req->query) httpd_query_key_value(req->query, "dest", dest, sizeof dest);
    const bool stream = strstr(dest, "stream") != NULL, sd = strstr(dest, "sd") != NULL;
    if (!stream && !sd) {
        reply(r, 400, JSON, "{\"error\":\"dest: stream, sd\"}");
        return;
    }
    char hdmi[4] = "";
    if (req->query) httpd_query_key_value(req->query, "hdmi", hdmi, sizeof hdmi);
    const bool tv = hdmi[0] == '1' && Q2E_VCFG_VMODE(board_cfg_vcfg()) == Q2E_VMODE_COLOR_TV;
    if (a2_screencap_take_ex(&r->cap, tv) != ESP_OK) {
        reply(r, 500, JSON, "{\"error\":\"can't read the screen\"}");
        return;
    }
    r->has_cap = true;
    if (sd && a2_screencap_save(&r->cap, NULL, r->path, sizeof r->path) != ESP_OK) {
        reply(r, 500, JSON, "{\"error\":\"can't write to the card\"}");
        return;
    }
    if (!stream) {
        FILE *m = out_begin(r);
        if (!m) { bad(r, 500, "out of memory"); return; }
        fputs("{\"path\":", m);
        out_str(m, r->path);
        fprintf(m, ",\"partial\":%s}", jbool(r->cap.partial));
        out_end(r, m);
        return;
    }
    r->status = 200;
    r->type = a2_screencap_mime(&r->cap);
    r->data = r->cap.data;
    r->len = r->cap.len;
    r->hdr[0][0] = "X-Capture-Partial";
    r->hdr[0][1] = r->cap.partial ? "1" : "0";
    if (sd) {
        r->hdr[1][0] = "X-Capture-Path";
        r->hdr[1][1] = r->path;
    }
}

/* 24 rows of the text page as ASCII. */
static void api_screen_text(const a2_api_req_t *req, a2_api_resp_t *r)
{
    if (a2_screencap_take(&r->cap) != ESP_OK) {
        reply(r, 500, JSON, "{\"error\":\"can't read the screen\"}");
        return;
    }
    r->has_cap = true;
    /* 40 columns per row plus a newline; the +1 is the terminator a2_screencap_text_row
     * writes, which a calloc-free malloc of exactly 24*81 did not have. */
    r->heap = malloc(24 * (size_t)(A2_SCREEN_ROW + 1));
    if (!r->heap) {
        reply(r, 500, JSON, "{\"error\":\"out of memory\"}");
        return;
    }
    char *o = r->heap;
    for (int row = 0; row < 24; row++) {
        a2_screencap_text_row(&r->cap, row, o);
        o += strlen(o);
        *o++ = '\n';
    }
    r->status = 200;
    r->type = "text/plain";
    r->data = (const uint8_t *)r->heap;
    r->len = o - r->heap;
}

/* Advance past a JSON string literal starting at the opening '"'. Returns pointer
 * past the closing '"', or NULL if unterminated. */
static const char *j_skip_str(const char *p)
{
    if (*p != '"') return NULL;
    p++;
    while (*p && *p != '"') {
        if (*p == '\\' && p[1]) p += 2;
        else p++;
    }
    return *p == '"' ? p + 1 : NULL;
}

/* Skip JSON whitespace. */
static const char *j_ws(const char *p)
{
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    return p;
}

/* The value after "key" in a JSON object, past the ':' and any whitespace.
 * Scans object keys properly so a key-like substring inside a string value
 * is never matched.  `key` is passed quoted, e.g. "\"slot\"". */
static const char *jval(const char *body, const char *key)
{
    if (!body || !key) return NULL;
    const size_t klen = strlen(key);
    const char *p = body;
    while (*p) {
        if (*p == '"') {
            if (strncmp(p, key, klen) == 0) {
                const char *after = j_ws(p + klen);
                if (*after == ':') return j_ws(after + 1);
            }
            const char *end = j_skip_str(p);
            if (!end) return NULL;
            p = end;
        } else {
            p++;
        }
    }
    return NULL;
}

static bool jint(const char *body, const char *key, int *out)
{
    const char *p = jval(body, key);
    return p && sscanf(p, "%d", out) == 1;
}

static bool jll(const char *body, const char *key, long long *out)
{
    const char *p = jval(body, key);
    return p && sscanf(p, "%lld", out) == 1;
}

static bool jstr(const char *body, const char *key, char *out, size_t size);
static int jbool_key(const char *body, const char *key);

/* One or more of: {"key":c,"buttons":b} {"keys_up":true} {"reset":1|0,"buttons":b}
 * {"pdl0":x,"pdl1":y,"buttons":b} {"text":"..."} {"action":"reset"} */
static void api_input(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = req->body ? req->body : "";
    int v, buttons = 0;
    jint(body, "\"buttons\"", &buttons);

    /* Every send reports, and a queue that could not take it is not "ok": the
     * route used to answer 200 for a keystroke that was dropped. */
    esp_err_t err = ESP_OK, e;
    char text[A2_TYPE_MAX + 1];   /* one over the limit: too long is refused, not cut */
    if (jstr(body, "\"text\"", text, sizeof text)) {
        e = a2_type_string(text);
        if (e != ESP_OK) err = e;
    }
    if (jint(body, "\"key\"", &v)) {
        if (v < 0 || v > 0x7F) {
            reply(r, 400, JSON, "{\"status\":\"error\",\"message\":\"key must be a 7-bit ASCII code (0..127)\"}");
            return;
        }
        e = a2_send_key((uint8_t)v, (uint8_t)buttons);
        if (e != ESP_OK) err = e;
    }
    if (jbool_key(body, "\"keys_up\"") == 1) { e = a2_send_keys_up(); if (e != ESP_OK) err = e; }
    if (jint(body, "\"reset\"", &v)) { e = a2_send_reset(v != 0, (uint8_t)buttons); if (e != ESP_OK) err = e; }
    if (jval(body, "\"pdl0\"") || jval(body, "\"pdl1\"") || jbool_key(body, "\"gamepad\"") == 1) {
        int pdl0 = Q2E_PKT_PADDLE_CENTER, pdl1 = Q2E_PKT_PADDLE_CENTER;
        jint(body, "\"pdl0\"", &pdl0);
        jint(body, "\"pdl1\"", &pdl1);
        if (pdl0 < 0) pdl0 = 0; else if (pdl0 > 255) pdl0 = 255;
        if (pdl1 < 0) pdl1 = 0; else if (pdl1 > 255) pdl1 = 255;
        e = a2_send_gamepad((uint8_t)buttons, (uint8_t)pdl0, (uint8_t)pdl1);
        if (e != ESP_OK) err = e;
    }
    if (jbool_key(body, "\"mouse\"") == 1 || jval(body, "\"dx\"") || jval(body, "\"dy\"")) {
        int dx = 0, dy = 0;
        jint(body, "\"dx\"", &dx);
        jint(body, "\"dy\"", &dy);
        if (dx < -Q2E_PKT_MOUSE_DELTA_MAX) dx = -Q2E_PKT_MOUSE_DELTA_MAX;
        else if (dx > Q2E_PKT_MOUSE_DELTA_MAX) dx = Q2E_PKT_MOUSE_DELTA_MAX;
        if (dy < -Q2E_PKT_MOUSE_DELTA_MAX) dy = -Q2E_PKT_MOUSE_DELTA_MAX;
        else if (dy > Q2E_PKT_MOUSE_DELTA_MAX) dy = Q2E_PKT_MOUSE_DELTA_MAX;
        e = a2_send_mouse((uint8_t)(buttons & Q2E_PKT_MOUSE_BTN_MASK), (int8_t)dx, (int8_t)dy);
        if (e != ESP_OK) err = e;
    }
    char act[16] = "";
    if (jstr(body, "\"action\"", act, sizeof act) && strcmp(act, "reset") == 0) {
        e = a2_reset_warm();
        if (e != ESP_OK) err = e;
    }
    if (err == ESP_ERR_INVALID_SIZE) {
        reply(r, 400, JSON, "{\"status\":\"error\",\"message\":\"text is longer than %u characters\"}",
              (unsigned)(A2_TYPE_MAX - 1));
        return;
    }
    if (err == ESP_ERR_TIMEOUT) {
        reply(r, 503, JSON, "{\"status\":\"error\",\"message\":\"the //e's input queue is full: try again\"}");
        return;
    }
    if (err != ESP_OK) {
        reply(r, 500, JSON, "{\"status\":\"error\",\"message\":\"%s\"}", esp_err_to_name(err));
        return;
    }
    reply(r, 200, JSON, "{\"status\":\"ok\"}");
}

/* ---- helpers ---- */

/* The string value of "key" in a JSON body, with the JSON escapes undone. */
static bool jstr(const char *body, const char *key, char *out, size_t size)
{
    const char *p = jval(body, key);
    if (!p || *p++ != '"') return false;
    size_t n = 0;
    while (*p && *p != '"' && n < size - 1) {
        if (p[0] == '\\' && p[1]) {
            p++;
            switch (*p) {
            case 'n':  out[n++] = '\n'; p++; break;
            case 'r':  out[n++] = '\r'; p++; break;
            case 't':  out[n++] = '\t'; p++; break;
            case 'b':  out[n++] = '\b'; p++; break;
            case 'f':  out[n++] = '\f'; p++; break;
            case 'u':
                if (isxdigit((unsigned char)p[1]) && isxdigit((unsigned char)p[2]) &&
                    isxdigit((unsigned char)p[3]) && isxdigit((unsigned char)p[4])) {
                    char hex[5] = { p[1], p[2], p[3], p[4], '\0' };
                    unsigned cp = (unsigned)strtoul(hex, NULL, 16);
                    if (cp > 0 && cp <= 0xFF) out[n++] = (char)cp;
                    p += 5;
                } else {
                    out[n++] = *p++;
                }
                break;
            default:   out[n++] = *p++; break;   /* \" \\ \/ */
            }
        } else {
            out[n++] = *p++;
        }
    }
    out[n] = '\0';
    return true;
}

/* 1 true, 0 false, -1 absent */
static int jbool_key(const char *body, const char *key)
{
    const char *p = jval(body, key);
    if (!p) return -1;
    return !strncmp(p, "true", 4) ? 1 : !strncmp(p, "false", 5) ? 0 : -1;
}

void a2_api_url_decode(char *s)
{
    char *o = s;
    for (const char *p = s; *p; p++) {
        if (*p == '%' && isxdigit((unsigned char)p[1]) && isxdigit((unsigned char)p[2])) {
            char hex[3] = { p[1], p[2], '\0' };
            unsigned c = (unsigned)strtoul(hex, NULL, 16);
            if (c != 0) *o++ = (char)c;
            p += 2;
        } else {
            *o++ = *p == '+' ? ' ' : *p;
        }
    }
    *o = '\0';
}

static bool qstr(const a2_api_req_t *req, const char *key, char *out, size_t size)
{
    if (!req->query || httpd_query_key_value(req->query, key, out, size) != ESP_OK) return false;
    a2_api_url_decode(out);
    return true;
}

bool a2_api_disk_name_ok(const char *name)
{
    const size_t len = name ? strlen(name) : 0;
    return len > 0 && len <= 120 && name[0] != '.' && !strchr(name, '/') && !strchr(name, '\\') && !strstr(name, "..");
}

static void bad(a2_api_resp_t *r, int status, const char *message)
{
    reply(r, status, JSON, "{\"status\":\"error\",\"message\":\"%s\"}", message);
}

static void ok(a2_api_resp_t *r)
{
    reply(r, 200, JSON, "{\"status\":\"ok\"}");
}

static const char *body_of(const a2_api_req_t *req)
{
    return req->body ? req->body : "";
}

/* Safe memory stream implementation for picolibc.
 * Upstream open_memstream in ESP-IDF 6.1.0 (esp_libc) has a 1-byte heap overflow bug:
 * __fmem_put checks mf->len == mf->pos before realloc, leaving no room for the '\0'
 * written by __fmem_flush on fclose. When writing a string of length == capacity
 * (such as /api/disks at 192 bytes), the flush writes '\0' 1 byte out-of-bounds,
 * corrupting the adjacent TLSF heap chunk and triggering panic loops. */
#define GET_BUF(mf) (*(mf->pbuf))
#define GET_SIZE(mf) (*(mf->psize))

struct __safe_file_mem {
    struct __file_ext xfile;
    char    **pbuf;
    size_t  *psize;
    size_t  len;
    size_t  pos;
};

static int __safe_fmem_put(char c, FILE *f)
{
    struct __safe_file_mem *mf = (struct __safe_file_mem *) f;
    if (mf->pos + 1 >= mf->len) {
        size_t newsize = (mf->len * 3 / 2) + 32;
        char *tmp = realloc(GET_BUF(mf), newsize);
        if (!tmp) return _FDEV_ERR;
        GET_BUF(mf) = tmp;
        mf->len = newsize;
    }
    GET_BUF(mf)[mf->pos++] = c;
    if (mf->pos > GET_SIZE(mf)) {
        GET_SIZE(mf) = mf->pos;
    }
    return (unsigned char) c;
}

static int __safe_fmem_get(FILE *f)
{
    struct __safe_file_mem *mf = (struct __safe_file_mem *) f;
    if (mf->pos < GET_SIZE(mf)) {
        int c = (unsigned char) GET_BUF(mf)[mf->pos++];
        return (c == '\0') ? _FDEV_EOF : c;
    }
    return _FDEV_ERR;
}

static int __safe_fmem_flush(FILE *f)
{
    struct __safe_file_mem *mf = (struct __safe_file_mem *) f;
    if (mf->pos >= mf->len) {
        size_t newsize = mf->pos + 16;
        char *tmp = realloc(GET_BUF(mf), newsize);
        if (!tmp) return _FDEV_ERR;
        GET_BUF(mf) = tmp;
        mf->len = newsize;
    }
    GET_BUF(mf)[mf->pos] = '\0';
    GET_SIZE(mf) = mf->pos;
    return 0;
}

static off_t __safe_fmem_seek(FILE *f, off_t pos, int whence)
{
    struct __safe_file_mem *mf = (struct __safe_file_mem *) f;
    switch (whence) {
    case SEEK_SET: break;
    case SEEK_CUR: pos += mf->pos; break;
    case SEEK_END: pos += GET_SIZE(mf); break;
    }
    if (pos < 0 || GET_SIZE(mf) < (size_t) pos) return EOF;
    mf->pos = pos;
    return pos;
}

static int __safe_fmem_close(FILE *f)
{
    __safe_fmem_flush(f);
    free(f);
    return 0;
}

static FILE *safe_open_memstream(char **buf, size_t *size)
{
    if (!buf || !size) {
        errno = EINVAL;
        return NULL;
    }
    struct __safe_file_mem *mf = calloc(1, sizeof(struct __safe_file_mem));
    if (!mf) {
        errno = ENOMEM;
        return NULL;
    }
    *buf = malloc(BUFSIZ);
    if (!*buf) {
        errno = ENOMEM;
        free(mf);
        return NULL;
    }
    *mf = (struct __safe_file_mem) {
        .xfile = FDEV_SETUP_EXT(__safe_fmem_put, __safe_fmem_get, __safe_fmem_flush, __safe_fmem_close,
                                __safe_fmem_seek, NULL, __SWR),
        .pbuf = buf,
        .psize = size,
        .len = BUFSIZ,
        .pos = 0,
    };
    *size = 0;
    (*buf)[0] = '\0';
    return (FILE *) mf;
}

/* For answers of any length.  Finish with out_end(). */
static FILE *out_begin(a2_api_resp_t *r)
{
    return safe_open_memstream(&r->heap, &r->heap_len);
}

static void out_end(a2_api_resp_t *r, FILE *m)
{
    fclose(m);
    r->status = 200;
    r->type = JSON;
    r->data = (const uint8_t *)r->heap;
    r->len = r->heap_len;
}

/* A JSON string, quotes included. */
static void out_str(FILE *m, const char *s)
{
    if (!s) s = "";
    fputc('"', m);
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        switch (*p) {
        case '"':  fputs("\\\"", m); break;
        case '\\': fputs("\\\\", m); break;
        case '\n': fputs("\\n", m);  break;
        case '\r': fputs("\\r", m);  break;
        case '\t': fputs("\\t", m);  break;
        default:
            if (*p < 0x20) fprintf(m, "\\u%04x", (unsigned)*p);
            else fputc(*p, m);
            break;
        }
    }
    fputc('"', m);
}

/* ---- disks ---- */

static void out_drive(FILE *m, const char *name, const char *path, bool mounted, const char *unit,
                      unsigned count, bool failed)
{
    fprintf(m, "\"%s\":{\"path\":", name);
    out_str(m, path);
    fprintf(m, ",\"mounted\":%s,\"%s\":%u,\"failed\":%s}",
            jbool(mounted), unit, count, jbool(failed));
}

static void api_disks(const a2_api_req_t *req, a2_api_resp_t *r)
{
    static const char *const names[4] = { "s6d1", "s6d2", "s7d1", "s7d2" };
    a2_disk_status_t d;
    a2_disk_get_status(&d);
    FILE *m = out_begin(r);
    if (!m) { bad(r, 500, "out of memory"); return; }
    fputc('{', m);
    for (int i = 0; i < 4; i++) {
        if (i) fputc(',', m);
        out_drive(m, names[i], d.path[i], d.mounted[i], i < 2 ? "bytes" : "blocks",
                  i < 2 ? d.bytes[i] : d.blocks[i - 2], d.mount_failed & (1u << i));
    }
    fprintf(m, ",\"floppy_slot\":%d,\"hd_slot\":%d,\"head\":%u,\"config_ok\":%s,\"save_failed\":[%s,%s]}",
            Q2E_SLOT_DISK2, Q2E_SLOT_PRODOS_HD,
            d.dsk_head, jbool(d.config_ok),
            jbool(d.save_failed & 1), jbool(d.save_failed & 2));
    out_end(r, m);
}

#define FLOPPY_NOT_SAVED "A floppy's changes could not be saved to the card: drives left as they were"

static void api_mount(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = body_of(req);
    int slot = Q2E_SLOT_DISK2 ? Q2E_SLOT_DISK2 : 6, drive = 1;
    char given[128] = "", path[320] = "";
    jint(body, "\"slot\"", &slot);
    jint(body, "\"drive\"", &drive);
    if (!jstr(body, "\"path\"", given, sizeof given)) {
        bad(r, 400, "Which slot, drive and file?");
        return;
    }
    /* Only the disk folder is mountable over the API.  A free path could mount
     * A2CONFIG.TXT or the splash, and slot 6 writes its image back in place.
     * The Web UI always sends /sdcard/Disks/<name>, so nothing legitimate is
     * lost; the USB console keeps the unrestricted form. */
    if (given[0] == '/') {
        const size_t root_len = strlen(A2_DISKS_DIR);
        if (strncmp(given, A2_DISKS_DIR "/", root_len + 1) != 0 ||
            strstr(given, "..") != NULL || strchr(given, '\\') != NULL) {
            bad(r, 400, "Only files in /sdcard/Disks can be mounted");
            return;
        }
        snprintf(path, sizeof path, "%s", given);
    } else {
        if (!a2_api_disk_name_ok(given)) {
            bad(r, 400, "Not a file name in /sdcard/Disks");
            return;
        }
        snprintf(path, sizeof path, A2_DISKS_DIR "/%s", given);
    }
    const bool ro = (jbool_key(body, "\"ro\"") == 1);
    const esp_err_t err = a2_disk_mount_ro(slot, drive, path, ro);
    if (err == ESP_OK) ok(r);
    else if (err == ESP_ERR_NOT_FINISHED) bad(r, 409, FLOPPY_NOT_SAVED);
    else if (err == ESP_ERR_NOT_ALLOWED) bad(r, 409, "That disk is already mounted in another drive");
    else if (err == ESP_ERR_NOT_FOUND) bad(r, 404, "No such file");
    else if (err == ESP_ERR_INVALID_ARG) bad(r, 400, "Which slot, drive and file?");
    else if (err == ESP_ERR_INVALID_STATE)
        bad(r, 400, (Q2E_SLOT_PRODOS_HD != 0 && slot == Q2E_SLOT_PRODOS_HD)
            ? "2IMG image is not in ProDOS order"
            : "Not a WOZ image: slot 6 takes WOZ 1/2 only");
    else if (err == ESP_ERR_INVALID_SIZE)
        bad(r, 400, "Wrong image size for this slot (slot 6: WOZ up to 1 MB; slot 7: whole 512-byte blocks up to 32 MB)");
    else bad(r, 500, "Mount failed");
}

static void api_unmount(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = body_of(req);
    int slot = Q2E_SLOT_DISK2 ? Q2E_SLOT_DISK2 : 6, drive = 1;
    jint(body, "\"slot\"", &slot);
    jint(body, "\"drive\"", &drive);
    const esp_err_t err = a2_disk_unmount(slot, drive);
    if (err == ESP_OK) ok(r);
    else if (err == ESP_ERR_NOT_FINISHED) bad(r, 409, FLOPPY_NOT_SAVED);
    else bad(r, 400, "Which slot and drive?");
}

static void api_disk_boot(const a2_api_req_t *req, a2_api_resp_t *r)
{
    char preset[32] = "";
    jstr(body_of(req), "\"preset\"", preset, sizeof preset);
    if (a2_disk_boot_preset(preset) == ESP_OK) ok(r);
    else bad(r, 400, "No such preset, or its disk is missing");
}

static void api_library(const a2_api_req_t *req, a2_api_resp_t *r)
{
    static const char *const exts[] = { ".woz", ".dsk", ".do", ".po", ".hdv", ".2mg", ".nib" };
    FILE *m = out_begin(r);
    if (!m) { bad(r, 500, "out of memory"); return; }
    fputc('[', m);
    mkdir(A2_DISKS_DIR, 0777);
    DIR *dir = opendir(A2_DISKS_DIR);
    bool first = true;
    struct dirent *de;
    while (dir && (de = readdir(dir)) != NULL) {
        const char *ext = strrchr(de->d_name, '.');
        if (de->d_name[0] == '.' || !ext) continue;
        bool wanted = false;
        for (size_t i = 0; i < sizeof exts / sizeof exts[0]; i++) wanted |= !strcasecmp(ext, exts[i]);
        if (!wanted) continue;
        char fpath[320];
        snprintf(fpath, sizeof fpath, A2_DISKS_DIR "/%s", de->d_name);
        struct stat st;
        const unsigned size = stat(fpath, &st) == 0 ? (unsigned)st.st_size : 0;
        fprintf(m, "%s{\"name\":", first ? "" : ",");
        out_str(m, de->d_name);
        fprintf(m, ",\"size\":%u}", size);
        first = false;
    }
    if (dir) closedir(dir);
    fputc(']', m);
    out_end(r, m);
}

/* GET /api/disks/file?name=&offset=&len=: a piece of a disk image, so a download is the same on both links. */
static void api_file_get(const a2_api_req_t *req, a2_api_resp_t *r)
{
    char name[128] = "", num[16];
    long offset = 0, len = FILE_CHUNK_MAX;
    qstr(req, "name", name, sizeof name);
    if (qstr(req, "offset", num, sizeof num)) offset = atol(num);
    if (qstr(req, "len", num, sizeof num)) len = atol(num);
    if (!a2_api_disk_name_ok(name) || offset < 0 || len <= 0 || len > FILE_CHUNK_MAX) {
        bad(r, 400, "name, offset, len up to 32768");
        return;
    }
    char fpath[320];
    snprintf(fpath, sizeof fpath, A2_DISKS_DIR "/%s", name);
    if (offset == 0) a2_disk_flush_if_mounted(fpath);
    struct stat st;
    if (stat(fpath, &st) != 0) {
        bad(r, 404, "No such file");
        return;
    }
    if (offset >= (long)st.st_size) {
        bad(r, 416, "offset is past the end of the file");
        return;
    }
    size_t want = (size_t)len;
    if ((size_t)st.st_size - (size_t)offset < want) {
        want = (size_t)st.st_size - (size_t)offset;
    }
    r->heap = (want > 4096) ? heap_caps_malloc(want, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT) : NULL;
    if (!r->heap) r->heap = malloc(want ? want : 1);
    if (!r->heap) {
        bad(r, 500, "Out of memory");          /* used to answer 200 with no body */
        return;
    }
    size_t got = 0;
    if (!a2_disk_read_file_chunk(fpath, offset, want, (uint8_t *)r->heap, &got)) {
        free(r->heap);
        r->heap = NULL;
        bad(r, 500, "Read failed");
        return;
    }
    r->status = 200;
    r->type = "application/octet-stream";
    r->data = (const uint8_t *)r->heap;
    r->len = got;
}

static void api_file_delete(const a2_api_req_t *req, a2_api_resp_t *r)
{
    char name[128] = "";
    qstr(req, "name", name, sizeof name);
    if (!a2_api_disk_name_ok(name)) {
        bad(r, 400, "Which file?");
        return;
    }
    char fpath[320];
    snprintf(fpath, sizeof fpath, A2_DISKS_DIR "/%s", name);
    if (a2_disk_path_mounted(fpath)) {
        bad(r, 409, "That disk is in a drive: eject it first");
        return;
    }
    if (unlink(fpath) == 0) ok(r);
    else bad(r, 404, "No such file");
}

/* ---- Wi-Fi ---- */

static void api_wifi(const a2_api_req_t *req, a2_api_resp_t *r)
{
    bool connected = false;
    char ip[32], ssid[33] = "";
    int rssi = 0;
    connected = wifi_ntp_link_info(ip, ssid, &rssi);
    char saved[33];
    wifi_ntp_saved_ssid(saved);
    FILE *m = out_begin(r);
    if (!m) { bad(r, 500, "out of memory"); return; }
    fputs("{\"connected\":", m);
    fputs(jbool(connected), m);
    fputs(",\"state\":", m);
    out_str(m, wifi_ntp_state());
    fputs(",\"ssid\":", m);
    out_str(m, ssid);
    fputs(",\"saved\":", m);
    out_str(m, saved);
    fputs(",\"error\":", m);
    out_str(m, wifi_ntp_error());
    fprintf(m, ",\"ip\":\"%s\",\"rssi\":%d,\"ap_ssid\":", ip, rssi);
    out_str(m, COPPER_AP_SSID);
    fprintf(m, ",\"ap_ip\":\"%s\"}", COPPER_AP_IP);
    out_end(r, m);
}

static void api_wifi_scan(const a2_api_req_t *req, a2_api_resp_t *r)
{
    uint16_t count = 20;
    wifi_ap_record_t *aps = calloc(count, sizeof *aps);
    if (!aps || wifi_ntp_scan(aps, &count) != ESP_OK) {
        free(aps);
        bad(r, 503, "The radio is busy: try again");
        return;
    }
    FILE *m = out_begin(r);
    if (!m) {
        free(aps);
        bad(r, 500, "out of memory");
        return;
    }
    fputc('[', m);
    bool first = true;
    for (int i = 0; i < count; i++) {
        if (!aps[i].ssid[0]) continue;
        fprintf(m, "%s{\"ssid\":", first ? "" : ",");
        out_str(m, (char *)aps[i].ssid);
        fprintf(m, ",\"rssi\":%d,\"auth\":%d}", aps[i].rssi, (int)aps[i].authmode);
        first = false;
    }
    free(aps);
    fputc(']', m);
    out_end(r, m);
}

static void api_wifi_set(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = body_of(req);
    /* One byte over each limit, so too long is refused rather than cut. */
    char ssid[34] = "", pass[65] = "";
    jstr(body, "\"ssid\"", ssid, sizeof ssid);
    if (!jstr(body, "\"password\"", pass, sizeof pass)) jstr(body, "\"pass\"", pass, sizeof pass);
    if (!ssid[0]) bad(r, 400, "Which network?");
    else if (wifi_set_credentials(ssid, pass) == ESP_OK)
        reply(r, 200, JSON, "{\"status\":\"ok\",\"message\":\"Joining...\"}");
    else bad(r, 400, "A network name is up to 32 characters, a password 8 to 63 or none");
}

static void api_wifi_off(const a2_api_req_t *req, a2_api_resp_t *r)
{
    wifi_ntp_disconnect();
    ok(r);
}

static void api_wifi_reconnect(const a2_api_req_t *req, a2_api_resp_t *r)
{
    wifi_ntp_reconnect();
    ok(r);
}

/* ---- board ---- */

static void api_config(const a2_api_req_t *req, a2_api_resp_t *r)
{
    char ip[32];
    wifi_ntp_link_info(ip, NULL, NULL);

    a2_status_t st;
    a2_get_status(&st);
    const uint8_t want = a2_video_wanted();
    const char *hdmi_video = "unknown";
    int hdmi_scanl = 0;
    if (st.tel_valid) {
        if (st.vcfg_present) {
            hdmi_video = q2e_vmode_name(Q2E_VCFG_VMODE(st.vcfg_echo));
            hdmi_scanl = q2e_scanl_percent(Q2E_VCFG_SCANL(st.vcfg_echo));
        } else {
            hdmi_video = "absent";
        }
    }

    const uint8_t awant = a2_audio_wanted();
    const uint8_t swant = a2_speed_wanted();

    reply(r, 200, JSON,
          "{\"chip\":\"ESP32-S3\",\"version\":\"%s\",\"splash\":%s,"
          "\"video\":\"%s\",\"scanlines\":%d,\"hdmi_video\":\"%s\",\"hdmi_scanlines\":%d,"
          "\"drive_sound\":%s,\"analog_audio\":%s,\"hdmi_audio\":%s,\"audio_present\":%s,\"http_ota\":true,"
          "\"speed\":%d,\"speed_known\":%s,\"slow_disk\":%s,\"speed_present\":%s,\"speed_echo\":%d,\"slow_disk_echo\":%s,"
          "\"ramworks\":\"%s\","
          "\"free_heap\":%u,\"psram_size\":%u,\"ip\":\"%s\",\"tz\":%d,\"auth_required\":%s,\"token\":\"%s\"}",
          FW_VERSION, jbool(a2_disk_splash_on()),
          q2e_vmode_name(Q2E_VCFG_VMODE(want)), q2e_scanl_percent(Q2E_VCFG_SCANL(want)),
          hdmi_video, hdmi_scanl,
          jbool(awant & Q2E_ACFG_DRIVE_SOUND), jbool(awant & Q2E_ACFG_ANALOG_AUDIO),
          jbool(awant & Q2E_ACFG_HDMI_AUDIO),
          jbool(st.tel_valid && st.acfg_present),
          (int)(swant & Q2E_SPD_MASK), jbool(st.tel_valid),
          jbool(swant & Q2E_SPD_SLOW_DISK),
          jbool(st.tel_valid && st.spd_present),
          (int)(st.spd_echo & Q2E_SPD_MASK), jbool(st.spd_echo & Q2E_SPD_SLOW_DISK),
          board_cfg_ram_name(board_cfg_ram()),
          (unsigned)esp_get_free_heap_size(), (unsigned)esp_psram_get_size(), ip,
          (int)board_cfg_tz(), jbool(board_cfg_auth_on()), board_cfg_token());
}

/* The token fields POST /api/config and POST /api/auth share: all checked before
 * anything is saved.  "enabled" and "auth_required" name the same switch. */
typedef struct {
    int  enabled;                      /* -1 absent, 0 off, 1 on */
    bool rotate;
    char token[A2_TOKEN_LEN + 1];      /* "" = keep the current one */
} auth_req_t;

static bool auth_parse(const char *body, auth_req_t *a, a2_api_resp_t *r)
{
    a->enabled = jbool_key(body, "\"enabled\"");
    if (a->enabled < 0) a->enabled = jbool_key(body, "\"auth_required\"");
    a->rotate = jbool_key(body, "\"rotate\"") == 1;
    char tok[16] = "";
    a->token[0] = '\0';
    if (jstr(body, "\"token\"", tok, sizeof tok) && tok[0]) {
        if (!board_cfg_token_valid(tok)) {
            bad(r, 400, "token must be 4 alphanumeric characters");
            return false;
        }
        memcpy(a->token, tok, sizeof a->token);   /* valid: exactly A2_TOKEN_LEN + NUL */
    }
    return true;
}

static esp_err_t auth_apply(const auth_req_t *a)
{
    esp_err_t err = ESP_OK;
    if (a->enabled >= 0) err = board_cfg_set_auth(a->enabled == 1);
    if (err == ESP_OK && a->rotate) err = board_cfg_rotate_token();
    else if (err == ESP_OK && a->token[0]) err = board_cfg_set_token(a->token);
    return err;
}

/* Parse an optional boolean key; returns false and fills 400 if present but invalid. */
static bool parse_opt_bool(const char *body, const char *key, const char *label, int *out, a2_api_resp_t *r)
{
    *out = -1;
    if (!jval(body, key)) return true;
    *out = jbool_key(body, key);
    if (*out < 0) {
        char msg[48];
        snprintf(msg, sizeof msg, "%s must be true or false", label);
        bad(r, 400, msg);
        return false;
    }
    return true;
}

static void api_config_set(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = body_of(req);

    /* Check every field present before saving any of them. */
    uint8_t vmode = 0, scanl = 0;
    const bool have_video = jval(body, "\"video\"") != NULL;
    const bool have_scanl = jval(body, "\"scanlines\"") != NULL;

    if (have_video) {
        char word[16];
        if (!jstr(body, "\"video\"", word, sizeof word) || !q2e_vmode_parse(word, &vmode)) {
            bad(r, 400, "video must be one of off, color_tv, green, amber, white");
            return;
        }
    }
    if (have_scanl) {
        int pct;
        if (!jint(body, "\"scanlines\"", &pct) || !q2e_scanl_parse(pct, &scanl)) {
            bad(r, 400, "scanlines must be 0, 25, 50 or 75");
            return;
        }
    }
    int splash = -1, drive_sound = -1, analog_audio = -1, hdmi_audio = -1, slow_disk = -1;
    if (!parse_opt_bool(body, "\"splash\"",       "splash",       &splash,       r)) return;
    if (!parse_opt_bool(body, "\"drive_sound\"",  "drive_sound",  &drive_sound,  r)) return;
    if (!parse_opt_bool(body, "\"analog_audio\"", "analog_audio", &analog_audio, r)) return;
    if (!parse_opt_bool(body, "\"hdmi_audio\"",   "hdmi_audio",   &hdmi_audio,   r)) return;
    if (!parse_opt_bool(body, "\"slow_disk\"",    "slow_disk",    &slow_disk,    r)) return;
    const bool have_drive_sound  = drive_sound >= 0;
    const bool have_analog_audio = analog_audio >= 0;
    const bool have_hdmi_audio   = hdmi_audio >= 0;

    /* CPU speed: 0 = 1.023 MHz, 1 = 3.58 MHz, 2 = 7.16 MHz (Q2E_SPD_*). */
    int speed_rate = -1;
    const bool have_speed = jval(body, "\"speed\"") != NULL;
    if (have_speed) {
        if (!jint(body, "\"speed\"", &speed_rate) || speed_rate < 0 || speed_rate >= Q2E_SPD_COUNT) {
            bad(r, 400, "speed must be 0 (1.023 MHz), 1 (3.58 MHz) or 2 (7.16 MHz)");
            return;
        }
    }

    /* RamWorks III memory size: "64KB", "256KB", "512KB", "1MB", "4MB", "8MB", "16MB" (or 0..6). */
    uint8_t ram_code = 0;
    const bool have_ram = jval(body, "\"ramworks\"") != NULL;
    if (have_ram) {
        char word[16];
        int code = -1;
        if (jstr(body, "\"ramworks\"", word, sizeof word) && board_cfg_ram_parse(word, &ram_code)) {
            /* parsed string */
        } else if (jint(body, "\"ramworks\"", &code) && code >= 0 && code < Q2E_RAM_COUNT) {
            ram_code = (uint8_t)code;
        } else {
            bad(r, 400, "ramworks must be 64KB, 256KB, 512KB, 1MB, 4MB, 8MB or 16MB");
            return;
        }
    }

    auth_req_t auth;
    if (!auth_parse(body, &auth, r)) return;

    if (have_video || have_scanl) {
        uint8_t next = a2_video_wanted();
        if (have_video) next = Q2E_VCFG(vmode, Q2E_VCFG_SCANL(next));
        if (have_scanl) next = Q2E_VCFG(Q2E_VCFG_VMODE(next), scanl);
        if (board_cfg_set_vcfg(next) != ESP_OK) {
            bad(r, 500, "could not save the video setting");
            return;
        }
    }
    if (have_drive_sound || have_analog_audio || have_hdmi_audio) {
        uint8_t next = a2_audio_wanted();
        if (drive_sound >= 0) {
            if (drive_sound) next |= Q2E_ACFG_DRIVE_SOUND;
            else next &= (uint8_t)~Q2E_ACFG_DRIVE_SOUND;
        }
        if (analog_audio >= 0) {
            if (analog_audio) next |= Q2E_ACFG_ANALOG_AUDIO;
            else next &= (uint8_t)~Q2E_ACFG_ANALOG_AUDIO;
        }
        if (hdmi_audio >= 0) {
            if (hdmi_audio) next |= Q2E_ACFG_HDMI_AUDIO;
            else next &= (uint8_t)~Q2E_ACFG_HDMI_AUDIO;
        }
        if (board_cfg_set_acfg(next) != ESP_OK) {
            bad(r, 500, "could not save the audio setting");
            return;
        }
    }
    if (have_speed || slow_disk >= 0) {
        uint8_t next = a2_speed_wanted();
        if (have_speed) next = (uint8_t)((next & Q2E_SPD_SLOW_DISK) | (uint8_t)speed_rate);
        if (slow_disk >= 0) {
            if (slow_disk) next |= Q2E_SPD_SLOW_DISK;
            else next &= (uint8_t)~Q2E_SPD_SLOW_DISK;
        }
        if (board_cfg_set_spd(next) != ESP_OK) {
            bad(r, 500, "could not save the CPU speed");
            return;
        }
    }
    if (have_ram) {
        if (board_cfg_set_ram(ram_code) != ESP_OK) {
            bad(r, 500, "could not save the RamWorks size");
            return;
        }
    }
    if (splash >= 0) a2_disk_set_splash(splash == 1);
    if (auth_apply(&auth) != ESP_OK) {
        bad(r, 500, "could not save the token setting");
        return;
    }

    ok(r);
}

/* GET /api/auth: whether token auth is required and current token */
static void api_auth(const a2_api_req_t *req, a2_api_resp_t *r)
{
    reply(r, 200, JSON, "{\"auth_required\":%s,\"token\":\"%s\"}",
          jbool(board_cfg_auth_on()), board_cfg_token());
}

/* POST /api/auth: set token requirement, rotate, or set custom token */
static void api_auth_set(const a2_api_req_t *req, a2_api_resp_t *r)
{
    auth_req_t auth;
    if (!auth_parse(body_of(req), &auth, r)) return;
    if (auth_apply(&auth) != ESP_OK) {
        bad(r, 500, "could not save the token setting");
        return;
    }
    reply(r, 200, JSON, "{\"status\":\"ok\",\"auth_required\":%s,\"token\":\"%s\"}",
          jbool(board_cfg_auth_on()), board_cfg_token());
}

static void rtc_reply(a2_api_resp_t *r, esp_err_t err, const char *fail)
{
    char dt[32] = "";
    float temp = 0.0f;
    bool osf = false;
    const esp_err_t read = rtc_get_info(dt, sizeof dt, &temp, &osf);
    if (err == ESP_OK && read == ESP_OK) {
        reply(r, 200, JSON, "{\"status\":\"ok\",\"datetime\":\"%s\",\"temp_c\":%.2f,\"osf\":%s,\"ntp_synced\":%s,\"tz\":%d}",
              dt, temp, jbool(osf), jbool(wifi_ntp_is_synced()), (int)board_cfg_tz());
    } else {
        bad(r, 500, fail);
    }
}

static void api_rtc(const a2_api_req_t *req, a2_api_resp_t *r)
{
    rtc_reply(r, ESP_OK, "RTC read failed");
}

static void api_rtc_set(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = body_of(req);
    int tz = board_cfg_tz();
    const bool have_tz = jint(body, "\"tz\"", &tz);
    if (have_tz) board_cfg_set_tz(tz);   /* persisted; it used to be RAM only */
    tz = board_cfg_tz();
    esp_err_t err = ESP_OK;
    if (jbool_key(body, "\"sync_ntp\"") == 1) {
        char server[64] = "";
        jstr(body, "\"server\"", server, sizeof server);
        err = wifi_ntp_sync_now(server[0] ? server : NULL);
        if (err == ESP_OK) err = rtc_program_from_system_time(tz);
    } else {
        long long ms = 0;
        if (jll(body, "\"epoch\"", &ms)) {
            err = rtc_sync_from_epoch((ms > 2000000000LL) ? (time_t)(ms / 1000) : (time_t)ms, tz);
        } else if (have_tz) {
            err = rtc_program_from_system_time(tz);
        }
    }
    rtc_reply(r, err, "RTC set failed");
}

static void ntp_reply(a2_api_resp_t *r, esp_err_t err)
{
    FILE *m = out_begin(r);
    if (!m) { bad(r, 500, "out of memory"); return; }
    fprintf(m, "{\"status\":\"%s\",\"synced\":%s,\"server\":", err == ESP_OK ? "ok" : "error", jbool(wifi_ntp_is_synced()));
    out_str(m, wifi_ntp_get_server());
    fprintf(m, ",\"epoch\":%lld}", (long long)time(NULL));
    out_end(r, m);
}

static void api_ntp(const a2_api_req_t *req, a2_api_resp_t *r)
{
    ntp_reply(r, ESP_OK);
}

static void api_ntp_sync(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = body_of(req);
    char server[64] = "";
    int tz = board_cfg_tz();
    jstr(body, "\"server\"", server, sizeof server);
    if (jint(body, "\"tz\"", &tz)) board_cfg_set_tz(tz);
    const esp_err_t err = wifi_ntp_sync_now(server[0] ? server : NULL);
    if (err == ESP_OK) rtc_program_from_system_time(board_cfg_tz());
    ntp_reply(r, err);
}

static void host_reply(a2_api_resp_t *r)
{
    q2e_usb_host_status_t hs = {0};
    q2e_usb_host_get_status(&hs);
    reply(r, 200, JSON,
          "{\"status\":\"ok\",\"power\":%s,\"fault\":%s,\"port\":\"J11 (USB-C Host)\","
          "\"initialized\":%s,\"keyboards\":%u,\"mice\":%u,\"gamepads\":%u,"
          "\"pdl0\":%u,\"pdl1\":%u,\"buttons\":%u}",
          jbool(usb_host_power_get()), jbool(usb_host_fault_get()),
          jbool(hs.initialized), hs.keyboards, hs.mice, hs.gamepads,
          hs.pdl0, hs.pdl1, hs.buttons);
}

static void api_host(const a2_api_req_t *req, a2_api_resp_t *r)
{
    host_reply(r);
}

static void api_host_set(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const int power = jbool_key(body_of(req), "\"power\"");
    if (power >= 0) usb_host_power_set(power == 1);
    host_reply(r);
}

/* GET /api/boot: what the next boot will do.  boots_from follows the //e's slot scan. */
static void api_boot(const a2_api_req_t *req, a2_api_resp_t *r)
{
    static const char *const names[4] = { "s6d1", "s6d2", "s7d1", "s7d2" };
    a2_disk_status_t d;
    a2_disk_get_status(&d);
    FILE *m = out_begin(r);
    if (!m) { bad(r, 500, "out of memory"); return; }
    const int boot = d.mounted[2] ? 2 : d.mounted[0] ? 0 : -1;
    fprintf(m, "{\"splash\":%s,\"boots_from\":\"%s\",\"s6d1\":", jbool(a2_disk_splash_on()),
            boot < 0 ? "prompt" : names[boot]);
    out_str(m, d.mounted[0] ? d.path[0] : "");
    fputs(",\"s6d2\":", m);
    out_str(m, d.mounted[1] ? d.path[1] : "");
    fputs(",\"s7d1\":", m);
    out_str(m, d.mounted[2] ? d.path[2] : "");
    fputs(",\"s7d2\":", m);
    out_str(m, d.mounted[3] ? d.path[3] : "");
    fputc('}', m);
    out_end(r, m);
}

/* POST /api/boot {"splash":bool, "restart":true}: splash is saved; restart
 * reboots now.  The ESP32 restarts, re-mounts the drives and releases the //e
 * through the FPGA handshake, which clears its warm-start vector first -- so
 * this is a cold start, not a RESET into whatever was running. */
static void api_boot_set(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = body_of(req);
    const int splash = jbool_key(body, "\"splash\""), restart = jbool_key(body, "\"restart\"");
    if (splash < 0 && restart < 0) {
        bad(r, 400, "expected splash or restart, true or false");
        return;
    }
    if (splash >= 0) a2_disk_set_splash(splash == 1);
    r->restart = restart == 1;
    ok(r);
}

static void api_system_reset(const a2_api_req_t *req, a2_api_resp_t *r)
{
    char action[24] = "";
    const char *body = body_of(req);
    jstr(body, "\"action\"", action, sizeof action);
    if (strcmp(action, "esp_restart") == 0) {
        r->restart = true;
        reply(r, 200, JSON, "{\"status\":\"restarting\"}");
        return;
    }
    if (strcmp(action, "cold") == 0) {
        a2_reset_cold();
        ok(r);
        return;
    }
    a2_reset_warm();
    ok(r);
}

static void api_system_debug(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = body_of(req);
    char level_str[32] = "";
    int level_int = -1;
    if (jstr(body, "\"level\"", level_str, sizeof level_str) || jint(body, "\"level\"", &level_int)) {
        /* The API takes a number or a name; the parser accepts both. */
        char num[8];
        if (!level_str[0]) snprintf(num, sizeof num, "%d", level_int);
        if (!copper_apply_log_level(level_str[0] ? level_str : num)) {
            bad(r, 400, "Unknown level. Use none, error, warn, info, debug, verbose, or 0-5");
            return;
        }
    }
    esp_log_level_t cur = copper_get_log_level();
    reply(r, 200, JSON, "{\"status\":\"ok\",\"level\":\"%s\",\"level_num\":%d}",
          copper_log_level_to_name(cur), (int)cur);
}

/* ---- Super Serial Card / virtual modem (PRD 15.2) ---- */

static void api_ssc(const a2_api_req_t *req, a2_api_resp_t *r)
{
    a2_status_t st;
    a2_get_status(&st);
    char modem[512];
    ssc_modem_status_json(modem, sizeof modem);
    /* Splice the card's presence into the modem's object. */
    reply(r, 200, JSON, "{\"card\":{\"present\":%s,\"tx\":%s,\"attn\":%s},%s",
          jbool(st.ssc_present), jbool(st.ssc_tx), jbool(st.ssc_attn), modem + 1);
}

/* {"action":"dial","host":"bbs.example.net","port":23}
 * {"action":"hangup"}
 * {"action":"at","command":"ATZ"} */
static void api_ssc_set(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = body_of(req);
    char action[16] = "";
    if (!jstr(body, "\"action\"", action, sizeof action)) {
        bad(r, 400, "action must be dial, hangup or at");
        return;
    }

    if (strcmp(action, "hangup") == 0) {
        ssc_modem_hangup();
        ok(r);
        return;
    }
    if (strcmp(action, "at") == 0) {
        char cmd[96];
        if (!jstr(body, "\"command\"", cmd, sizeof cmd) || !cmd[0]) {
            bad(r, 400, "command is required");
            return;
        }
        ssc_modem_type(cmd);
        ok(r);
        return;
    }
    if (strcmp(action, "dial") == 0) {
        char host[64];
        int port = 23;
        if (!jstr(body, "\"host\"", host, sizeof host) || !host[0]) {
            bad(r, 400, "host is required");
            return;
        }
        jint(body, "\"port\"", &port);
        if (port < 1 || port > 65535) port = 23;
        char line[96];
        snprintf(line, sizeof line, "ATDT %s:%d", host, port);
        ssc_modem_type(line);
        ok(r);
        return;
    }
    bad(r, 400, "action must be dial, hangup or at");
}

/* ---- boot splash artwork (SPIFFS) --------------------------------------- */

/* GET /api/splash: what the next boot will draw, and where it comes from. */
static void api_splash(const a2_api_req_t *req, a2_api_resp_t *r)
{
    a2_status_t st;
    a2_get_status(&st);
    if (st.tel_valid && st.fb_present) {
        reply(r, 200, JSON,
              "{\"enabled\":%s,\"source\":\"fb\",\"width\":720,\"height\":480,\"bytes\":%u,\"max\":%u,\"stored\":0}",
              jbool(a2_disk_splash_on()), (unsigned)(720 * 480), (unsigned)(720 * 480));
        return;
    }
    const bool custom = splash_store_init() && splash_store_present();
    reply(r, 200, JSON,
          "{\"enabled\":%s,\"source\":\"%s\",\"bytes\":%u,\"max\":%u,\"stored\":%u}",
          jbool(a2_disk_splash_on()), custom ? "custom" : "builtin",
          (unsigned)(custom ? SPLASH_ART_BYTES : 0), (unsigned)SPLASH_ART_BYTES,
          (unsigned)splash_store_size());
}

/* GET /api/splash/data: 720x480 paletted RLE ("QFB1" + pal + rle) when fb_present,
 * else legacy 160 rows of 40 bytes HGR. */
static void api_splash_data(const a2_api_req_t *req, a2_api_resp_t *r)
{
    a2_status_t st;
    a2_get_status(&st);
    if (st.tel_valid && st.fb_present) {
        const uint8_t *pal = NULL, *rle = NULL;
        size_t pal_len = 0;
        const size_t rle_len = a2_disk_splash_fb_rle(&pal, &pal_len, &rle);
        const size_t total = 8 + pal_len + rle_len;
        r->heap = malloc(total);
        if (!r->heap) {
            bad(r, 500, "out of memory");
            return;
        }
        uint8_t *p = (uint8_t *)r->heap;
        p[0] = 'Q'; p[1] = 'F'; p[2] = 'B'; p[3] = '1';
        p[4] = (uint8_t)(720 & 0xff); p[5] = (uint8_t)(720 >> 8);
        p[6] = (uint8_t)(480 & 0xff); p[7] = (uint8_t)(480 >> 8);
        memcpy(p + 8, pal, pal_len);
        memcpy(p + 8 + pal_len, rle, rle_len);
        r->status = 200;
        r->type = "application/octet-stream";
        r->data = (const uint8_t *)r->heap;
        r->len = total;
        return;
    }

    r->heap = malloc(SPLASH_ART_BYTES);
    if (!r->heap) {
        bad(r, 500, "out of memory");
        return;
    }
    /* Read the file, not a2_disk_splash_art(): that is the copy the boot loaded,
     * and it must still show an upload made since. */
    if (!splash_store_init() || !splash_store_read((uint8_t *)r->heap, SPLASH_ART_BYTES))
        memcpy(r->heap, a2_disk_splash_art(), SPLASH_ART_BYTES);
    r->status = 200;
    r->type = "application/octet-stream";
    r->data = (const uint8_t *)r->heap;
    r->len = SPLASH_ART_BYTES;
}

/* DELETE /api/splash: drop the custom artwork; the built-in one is used again. */
static void api_splash_clear(const a2_api_req_t *req, a2_api_resp_t *r)
{
    if (!splash_store_init()) {
        bad(r, 500, "no splash storage (SPIFFS)");
        return;
    }
    if (!splash_store_clear()) {
        bad(r, 500, "could not delete the splash");
        return;
    }
    ok(r);
}

/* GET /api/printer: returns captured printer buffer as JSON or raw text. */
static void api_printer(const a2_api_req_t *req, a2_api_resp_t *r)
{
    if (req->query && strstr(req->query, "raw=1")) {
        size_t len = printer_get_len();
        r->heap = heap_caps_malloc(len + 1, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
        if (!r->heap) r->heap = malloc(len + 1);
        if (!r->heap) {
            bad(r, 500, "out of memory");
            return;
        }
        size_t copied = printer_copy((uint8_t *)r->heap, len);
        ((char *)r->heap)[copied] = '\0';
        r->status = 200;
        r->type = "text/plain";
        r->data = (const uint8_t *)r->heap;
        r->len = copied;
    } else {
        char *json = printer_to_json();
        if (!json) {
            bad(r, 500, "out of memory");
            return;
        }
        r->heap = json;
        r->status = 200;
        r->type = "application/json";
        r->data = (const uint8_t *)r->heap;
        r->len = strlen(json);
    }
}

/* POST /api/printer/clear: clears captured printer buffer. */
static void api_printer_clear(const a2_api_req_t *req, a2_api_resp_t *r)
{
    printer_clear();
    ok(r);
}

#define A2_PROFILES_DIR "/sdcard/Profiles"

static bool is_factory_preset_name(const char *name)
{
    return !name || !name[0]
        || strcasecmp(name, "core") == 0
        || strcasecmp(name, "cpm") == 0
        || strcasecmp(name, "diagnostic") == 0
        || strcasecmp(name, "gaming") == 0
        || strcasecmp(name, "gui") == 0
        || strcasecmp(name, "pcpi") == 0;
}

static bool valid_profile_slug(const char *name)
{
    if (!name || !name[0] || strlen(name) > 40) return false;
    for (const char *p = name; *p; p++) {
        const unsigned char c = (unsigned char)*p;
        if (!isalnum(c) && c != '_' && c != '-') return false;
    }
    return true;
}

/* POST /api/system/flash_done: set one-shot flash-reset flag for next boot. */
static void api_system_flash_done(const a2_api_req_t *req, a2_api_resp_t *r)
{
    (void)req;
    if (board_cfg_mark_flashed() != ESP_OK) {
        bad(r, 500, "Could not mark flash-reset flag");
        return;
    }
    ok(r);
}

/* POST /api/config/reset: reset machine settings (and optionally drives) to active profile defaults. */
static void api_config_reset(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = req->body ? req->body : "";
    if (board_cfg_reset_to_profile() != ESP_OK) {
        bad(r, 500, "Could not reset machine settings");
        return;
    }
    const bool reset_drives = jbool_key(body, "\"drives\"") == 1;
    if (reset_drives) {
        a2_disk_reset_drives_to_profile();
    }
    reply(r, 200, JSON, "{\"status\":\"ok\",\"profile\":\"%s\",\"drives_reset\":%s}",
          Q2E_PROFILE_NAME, jbool(reset_drives));
}

/* GET /api/profiles: list custom profiles saved in /sdcard/Profiles/ + read-only factory presets. */
static void api_profiles_list(const a2_api_req_t *req, a2_api_resp_t *r)
{
    (void)req;
    mkdir(A2_PROFILES_DIR, 0777);
    FILE *m = out_begin(r);
    if (!m) { bad(r, 500, "out of memory"); return; }
    fputs("{\"factory_presets\":[\"core\",\"cpm\",\"diagnostic\",\"gaming\",\"gui\",\"pcpi\"],\"custom\":[", m);
    DIR *d = opendir(A2_PROFILES_DIR);
    bool first = true;
    if (d) {
        struct dirent *e;
        while ((e = readdir(d)) != NULL) {
            const size_t n = strlen(e->d_name);
            if (n <= 5 || strcasecmp(e->d_name + n - 5, ".json") != 0) continue;
            char path[288];
            snprintf(path, sizeof path, A2_PROFILES_DIR "/%s", e->d_name);
            FILE *f = fopen(path, "r");
            if (!f) continue;
            char buf[2048];
            const size_t rd = fread(buf, 1, sizeof buf - 1, f);
            fclose(f);
            buf[rd] = '\0';
            /* Trim leading/trailing whitespace and verify it looks like a JSON object. */
            char *p = buf;
            while (*p && isspace((unsigned char)*p)) p++;
            if (*p != '{') continue;
            if (!first) fputc(',', m);
            first = false;
            fputs(p, m);
        }
        closedir(d);
    }
    fputs("]}", m);
    out_end(r, m);
}

/* POST /api/profiles: save a custom profile JSON to /sdcard/Profiles/<name>.json. */
static void api_profiles_save(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = req->body ? req->body : "";
    char name[48] = "";
    if (!jstr(body, "\"name\"", name, sizeof name) || !valid_profile_slug(name)) {
        bad(r, 400, "Invalid profile name (letters, digits, '_' and '-' only)");
        return;
    }
    if (is_factory_preset_name(name)) {
        bad(r, 403, "Factory presets are read-only and cannot be overwritten");
        return;
    }
    mkdir(A2_PROFILES_DIR, 0777);
    char path[128];
    snprintf(path, sizeof path, A2_PROFILES_DIR "/%s.json", name);
    FILE *f = fopen(path, "w");
    if (!f) {
        bad(r, 500, "Could not write profile to SD card");
        return;
    }
    fputs(body, f);
    fputc('\n', f);
    fclose(f);
    reply(r, 200, JSON, "{\"status\":\"ok\",\"name\":\"%s\",\"path\":\"%s\"}", name, path);
}

/* DELETE /api/profiles?name=<name>: delete a saved custom profile from SD card. */
static void api_profiles_delete(const a2_api_req_t *req, a2_api_resp_t *r)
{
    char name[48] = "";
    if (!req->query || httpd_query_key_value(req->query, "name", name, sizeof name) != ESP_OK ||
        !valid_profile_slug(name)) {
        bad(r, 400, "Missing or invalid profile name");
        return;
    }
    if (is_factory_preset_name(name)) {
        bad(r, 403, "Factory presets are read-only and cannot be deleted");
        return;
    }
    char path[128];
    snprintf(path, sizeof path, A2_PROFILES_DIR "/%s.json", name);
    if (unlink(path) != 0) {
        bad(r, 404, "Custom profile not found");
        return;
    }
    ok(r);
}

/* POST /api/profiles/apply {"name":"..."}: apply a saved custom profile's runtime settings & drives. */
static void api_profiles_apply(const a2_api_req_t *req, a2_api_resp_t *r)
{
    const char *body = req->body ? req->body : "";
    char name[48] = "";
    if (!jstr(body, "\"name\"", name, sizeof name) || !valid_profile_slug(name)) {
        bad(r, 400, "Missing or invalid profile name");
        return;
    }
    char path[128];
    snprintf(path, sizeof path, A2_PROFILES_DIR "/%s.json", name);
    FILE *f = fopen(path, "r");
    if (!f) {
        bad(r, 404, "Custom profile not found on SD card");
        return;
    }
    char buf[2048];
    const size_t rd = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    buf[rd] = '\0';

    /* Apply runtime video + scanlines */
    uint8_t vcfg = board_cfg_vcfg();
    char vmode_str[24] = "";
    if (jstr(buf, "\"video\"", vmode_str, sizeof vmode_str)) {
        uint8_t vm = 0;
        if (q2e_vmode_parse(vmode_str, &vm)) {
            vcfg = Q2E_VCFG(vm, Q2E_VCFG_SCANL(vcfg));
        }
    }
    int scanl_pct = -1;
    if (jint(buf, "\"scanlines\"", &scanl_pct)) {
        uint8_t sc = 0;
        if (q2e_scanl_parse(scanl_pct, &sc)) {
            vcfg = Q2E_VCFG(Q2E_VCFG_VMODE(vcfg), sc);
        }
    }
    board_cfg_set_vcfg(vcfg);

    /* Apply CPU speed */
    int spd = -1;
    if (jint(buf, "\"speed\"", &spd) && spd >= 0 && spd < Q2E_SPD_COUNT) {
        board_cfg_set_spd((uint8_t)((board_cfg_spd() & Q2E_SPD_SLOW_DISK) | (uint8_t)spd));
    }

    /* Apply RamWorks III size */
    char rw_str[16] = "";
    if (jstr(buf, "\"ramworks\"", rw_str, sizeof rw_str)) {
        uint8_t rw_code = 0;
        if (board_cfg_ram_parse(rw_str, &rw_code)) {
            board_cfg_set_ram(rw_code);
        }
    }

    /* Apply starting drives if present */
    char d0[128] = "", d1[128] = "", d2[128] = "", d3[128] = "";
    const bool has_drives = strstr(buf, "\"drives\"") != NULL;
    if (has_drives) {
        jstr(buf, "\"s6d1\"", d0, sizeof d0);
        jstr(buf, "\"s6d2\"", d1, sizeof d1);
        jstr(buf, "\"s7d1\"", d2, sizeof d2);
        jstr(buf, "\"s7d2\"", d3, sizeof d3);
        const char *specs[4] = { d0, d1, d2, d3 };
        a2_disk_apply_drives(specs);
    }

    reply(r, 200, JSON, "{\"status\":\"ok\",\"applied\":\"%s\"}", name);
}

/* GET /api/profile: reports the active machine profile, installed slot cards, and staged ROM. */
static void api_profile_get(const a2_api_req_t *req, a2_api_resp_t *r)
{
    (void)req;
    a2_status_t st = {0};
    a2_get_status(&st);
#ifdef Q2E_DEBUGGER
    const bool dbg_on = st.image_developer;
#else
    const bool dbg_on = false;
#endif
#ifdef Q2E_PROFILE_BASE
    const char *base = Q2E_PROFILE_BASE;
#else
    const char *base = "";
#endif
#ifdef Q2E_PROFILE_CUSTOM
    const bool is_custom = Q2E_PROFILE_CUSTOM != 0;
#else
    const bool is_custom = false;
#endif
    char s3_name[40];
    if (q2e_slot_info[3].populated && strncmp(q2e_slot_info[3].card_name, "RAMWORKS", 8) == 0) {
        snprintf(s3_name, sizeof s3_name, "RAMWORKS III %s", board_cfg_ram_name(board_cfg_ram()));
    } else {
        snprintf(s3_name, sizeof s3_name, "%s", q2e_slot_info[3].card_name);
    }

    reply(r, 200, JSON,
          "{\"profile\":\"%s\",\"description\":\"%s\",\"base\":\"%s\",\"custom\":%s,"
          "\"debugger\":%s,\"modified\":%s,\"just_flashed\":%s,\"card_mask\":%d,"
          "\"toolchains\":{\"can_build_rtl\":false,\"can_build_fw\":false,\"mode\":\"runtime_only\"},"
          "\"motherboard\":{\"ramworks\":\"%s\",\"clock\":\"%s\",\"rom_set\":\"%s\",\"rom_staged\":%s},"
          "\"slots\":{\"1\":\"%s\",\"2\":\"%s\",\"3\":\"%s\",\"4\":\"%s\",\"5\":\"%s\",\"6\":\"%s\",\"7\":\"%s\"}}\n",
          Q2E_PROFILE_NAME, Q2E_PROFILE_DESC, base, jbool(is_custom),
          jbool(dbg_on), jbool(board_cfg_has_overrides()), jbool(board_cfg_just_flashed()),
          Q2E_ACTIVE_CARDS_MASK,
          board_cfg_ram_name(board_cfg_ram()), Q2E_CLOCK_TYPE,
          a2_rom_active_set(), a2_rom_is_staged() ? "true" : "false",
          q2e_slot_info[1].card_name, q2e_slot_info[2].card_name,
          s3_name, q2e_slot_info[4].card_name,
          q2e_slot_info[5].card_name, q2e_slot_info[6].card_name,
          q2e_slot_info[7].card_name);
}

const a2_api_route_t a2_api_routes[] = {
    { "GET",  "/api/profile",        api_profile_get },
    { "GET",  "/api/profiles",       api_profiles_list },
    { "POST", "/api/profiles",       api_profiles_save },
    { "DELETE", "/api/profiles",     api_profiles_delete },
    { "POST", "/api/profiles/apply", api_profiles_apply },
    { "GET",  "/api/printer",        api_printer },
    { "POST", "/api/printer/clear",  api_printer_clear },
    { "GET",  "/api/status",         api_status },
    { "GET",  "/api/screen",         api_screen },
    { "GET",  "/api/screen/capture", api_capture },
    { "GET",  "/api/screen/text",    api_screen_text },
    { "POST", "/api/input",          api_input },
    { "GET",  "/api/disks",          api_disks },
    { "POST", "/api/disks/mount",    api_mount },
    { "POST", "/api/disks/unmount",  api_unmount },
    { "POST", "/api/disks/boot",     api_disk_boot },
    { "GET",  "/api/disks/library",  api_library },
    { "GET",  "/api/disks/file",     api_file_get },
    { "DELETE", "/api/disks/file",   api_file_delete },
    { "GET",  "/api/wifi",           api_wifi },
    { "POST", "/api/wifi",           api_wifi_set },
    { "GET",  "/api/wifi/scan",      api_wifi_scan },
    { "POST", "/api/wifi/disconnect", api_wifi_off },
    { "POST", "/api/wifi/reconnect", api_wifi_reconnect },
    { "GET",  "/api/config",         api_config },
    { "POST", "/api/config",         api_config_set },
    { "POST", "/api/config/reset",   api_config_reset },
    { "GET",  "/api/auth",           api_auth },
    { "POST", "/api/auth",           api_auth_set },
    { "GET",  "/api/splash",         api_splash },
    { "GET",  "/api/splash/data",    api_splash_data },
    { "DELETE", "/api/splash",       api_splash_clear },
    { "GET",  "/api/ssc",            api_ssc },
    { "POST", "/api/ssc",            api_ssc_set },
    { "GET",  "/api/rtc",            api_rtc },
    { "POST", "/api/rtc",            api_rtc_set },
    { "GET",  "/api/ntp",            api_ntp },
    { "POST", "/api/ntp",            api_ntp_sync },
    { "GET",  "/api/host",           api_host },
    { "POST", "/api/host",           api_host_set },
    { "GET",  "/api/boot",           api_boot },
    { "POST", "/api/boot",           api_boot_set },
    { "GET",  "/api/system/debug",   api_system_debug },
    { "POST", "/api/system/debug",   api_system_debug },
    { "POST", "/api/system/reset",   api_system_reset },
    { "POST", "/api/system/flash_done", api_system_flash_done },
    { NULL, NULL, NULL },
};

void a2_api_call(const char *method, const char *path, const a2_api_req_t *req, a2_api_resp_t *r)
{
    r->status = 500;
    r->type = JSON;
    r->data = NULL;
    r->len = 0;
    r->has_cap = false;
    r->heap = NULL;
    r->heap_len = 0;
    r->restart = false;
    memset(r->hdr, 0, sizeof r->hdr);
    r->path[0] = '\0';
    bool known = false;
    for (const a2_api_route_t *route = a2_api_routes; route->path; route++) {
        if (strcmp(route->path, path) != 0) continue;
        known = true;
        if (strcmp(route->method, method) == 0) {
            route->fn(req, r);
            return;
        }
    }
    if (known) reply(r, 405, JSON, "{\"error\":\"method not allowed\"}");
    else       reply(r, 404, JSON, "{\"error\":\"not found\"}");
}

void a2_api_free(a2_api_resp_t *r)
{
    if (r->has_cap) a2_screencap_free(&r->cap);
    r->has_cap = false;
    free(r->heap);
    r->heap = NULL;
    if (r->restart) { /* the answer has gone by now */
        vTaskDelay(pdMS_TO_TICKS(200));
        esp_restart();
    }
}
