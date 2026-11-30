/*
 * a2_screencap.c - see a2_screencap.h.
 *
 * The render follows video_generator.v: every graphics mode makes one line of 560 samples at four
 * to a colour cycle, and one decode reads the colour out of the window s[x-2..x+1].  Text is green
 * phosphor, as the RTL's "sharp" setting: the capture renders that unless asked for Color TV (a2_screencap_take_ex)
 * (SPI 0x43).  So the colours can only
 * be the decoder's 125 (luma, I, Q) results plus text's two: an indexed PNG always fits.
 *
 * Should aux RAM fail to read, 80-column and double-res modes draw their main half in the
 * 40-column layout and set `partial`.
 */
#include "a2_screencap.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <sys/stat.h>
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "miniz.h"
#include "splash_store.h"
#include "a2_web_input.h"
#include "q2e_protocol.h"
#include "rtc_test.h"

static const char *TAG = "copper_screencap";

#define WIDTH   560
#define LINES   192
#define HEIGHT  (LINES * 2)    /* lines doubled: the //e's 4:3 shape, as HDMI shows it */

#define PAL_TEXT_ON  125
#define PAL_TEXT_OFF 126
#define PAL_COUNT    127      /* the sharp decode's fixed entries; Color TV adds its own after them */
#define PAL_MAX      256

#define BMP_HEAD  (14 + 40 + PAL_MAX * 4)
#define BMP_SIZE  (BMP_HEAD + WIDTH * HEIGHT)
#define PNG_RAW   ((WIDTH + 1) * HEIGHT)

static uint8_t clamp8(int v)
{
    return v < 0 ? 0 : v > 255 ? 255 : v;
}

/* One capture's palette: the 127 sharp entries, then whatever colours Color TV produced. */
typedef struct { uint8_t rgb[PAL_MAX][3]; int n; } pal_t;

/* video_generator.v's constants */
static void pal_rgb(int n, uint8_t rgb[3])
{
    if (n == PAL_TEXT_ON)  { rgb[0] = 0x20; rgb[1] = 0xE8; rgb[2] = 0x20; return; }
    if (n == PAL_TEXT_OFF) { rgb[0] = 0x02; rgb[1] = 0x06; rgb[2] = 0x02; return; }
    const int y = n / 25, i = (n % 25) / 5 - 2, q = n % 5 - 2;
    rgb[0] = clamp8(64 * y + 80 * i);
    rgb[1] = clamp8(64 * y - 40 * i - 20 * q);
    rgb[2] = clamp8(64 * y + 100 * q);
}

static void pal_init(pal_t *p)
{
    for (int n = 0; n < PAL_COUNT; n++) pal_rgb(n, p->rgb[n]);
    p->n = PAL_COUNT;
}

/* The index of an RGB colour, added to the palette if it isn't there; the nearest entry once full. */
static uint8_t pal_add(pal_t *p, int r, int g, int b)
{
    int best = 0, best_d = 1 << 30;
    for (int n = PAL_COUNT; n < p->n; n++) {
        const int d = abs(p->rgb[n][0] - r) + abs(p->rgb[n][1] - g) + abs(p->rgb[n][2] - b);
        if (d == 0) return (uint8_t)n;
        if (d < best_d) { best_d = d; best = n; }
    }
    if (p->n < PAL_MAX) {
        p->rgb[p->n][0] = r; p->rgb[p->n][1] = g; p->rgb[p->n][2] = b;
        return (uint8_t)p->n++;
    }
    return (uint8_t)best;
}

/* Uses a2_text_row_offset / a2_hgr_line_offset (a2_screencap.h). */

/* The text glyphs are the board's own character ROM, the one the FPGA was staged with
 * (/spiffs/roms/, flash_bundle.py): the firmware carries no Apple ROM.  Read once;
 * without it text renders blank. */
static uint8_t *s_char_rom;     /* the first 2 KB: the half video_generator.v addresses here */
static StaticSemaphore_t s_char_rom_mux_buf;
static SemaphoreHandle_t s_char_rom_mux;
static portMUX_TYPE s_char_rom_init_mux = portMUX_INITIALIZER_UNLOCKED;

static bool char_rom_load(void)
{
    if (s_char_rom) return true;
    if (!s_char_rom_mux) {
        portENTER_CRITICAL(&s_char_rom_init_mux);
        if (!s_char_rom_mux) s_char_rom_mux = xSemaphoreCreateMutexStatic(&s_char_rom_mux_buf);
        portEXIT_CRITICAL(&s_char_rom_init_mux);
    }
    xSemaphoreTake(s_char_rom_mux, portMAX_DELAY);
    if (s_char_rom) {
        xSemaphoreGive(s_char_rom_mux);
        return true;
    }
    if (!splash_store_init()) {
        xSemaphoreGive(s_char_rom_mux);
        return false;
    }
    FILE *f = fopen("/spiffs/roms/apple2e_char.rom", "rb");
    if (!f) {
        xSemaphoreGive(s_char_rom_mux);
        return false;
    }
    uint8_t *buf = heap_caps_malloc(2048, MALLOC_CAP_SPIRAM);
    const bool ok = buf && fread(buf, 1, 2048, f) == 2048;
    fclose(f);
    if (!ok) {
        heap_caps_free(buf);
        ESP_LOGW(TAG, "No character ROM in /spiffs/roms/: text in captures is blank");
        xSemaphoreGive(s_char_rom_mux);
        return false;
    }
    __sync_synchronize();
    s_char_rom = buf;
    xSemaphoreGive(s_char_rom_mux);
    return true;
}

/* The ROM address video_generator.v makes, with the flash clock held on inverse. */
static uint8_t glyph_row(uint8_t c, int row, bool altchar)
{
    if (!s_char_rom) return 0xFF;   /* active-low dots: all off */
    const int a10 = c >> 7;
    const int a9  = (c & 0x40) && ((c & 0x80) || altchar);
    return s_char_rom[(a10 << 10) | (a9 << 9) | ((c & 0x3F) << 3) | row];
}

/* phase: double hi-res sits one dot later against the subcarrier. */
static void ntsc_decode(const uint8_t *s, uint8_t *px, int phase)
{
    for (int x = 0; x < WIDTH; x++) {
        int y = 0, i = 0, q = 0;
        for (int k = x - 2; k <= x + 1; k++) {
            if (k < 0 || k >= WIDTH || !s[k]) continue;
            y++;
            switch ((k + phase) & 3) {
            case 0: i++; break;
            case 1: q++; break;
            case 2: i--; break;
            default: q--; break;
            }
        }
        px[x] = y * 25 + (i + 2) * 5 + (q + 2);
    }
}

/* The same decode with Color TV on: video_generator.v's 8-sample window (hist[0..7] = s[x+3..x-4])
 * with chroma weights 1,2,3,4,4,3,2,1 (luma still the 4 middle samples).  Checked against the RTL's
 * equations for both phases (decision 64).  The colour matrix is the RTL's:
 * R = 64Y + 16I, G = 64Y - 8I - 4Q, B = 64Y + 20Q, with I and Q in units of 1/5 of a sample. */
static void ntsc_decode_tv(const uint8_t *s, uint8_t *px, int phase, pal_t *pal)
{
    static const int w[8] = { 1, 2, 3, 4, 4, 3, 2, 1 };
    for (int x = 0; x < WIDTH; x++) {
        int y = 0, i = 0, q = 0;
        for (int j = 0; j < 8; j++) {
            const int k = x + 3 - j;
            if (k < 0 || k >= WIDTH || !s[k]) continue;
            if (j >= 2 && j <= 5) y++;
            switch ((k + phase) & 3) {
            case 0: i += w[j]; break;
            case 1: q += w[j]; break;
            case 2: i -= w[j]; break;
            default: q -= w[j]; break;
            }
        }
        px[x] = pal_add(pal, clamp8(64 * y + 16 * i), clamp8(64 * y - 8 * i - 4 * q), clamp8(64 * y + 20 * q));
    }
}

/* 7 dots a byte, 2 samples a dot: a byte with bit 7 set runs one sample late. */
static void hires_samples(const uint8_t *line, uint8_t *s)
{
    int prev = 0;
    for (int col = 0; col < 40; col++) {
        const uint8_t m = line[col];
        for (int d = 0; d < 7; d++) {
            const int cur = (m >> d) & 1;
            s[col * 14 + d * 2] = (m & 0x80) ? (d ? (m >> (d - 1)) & 1 : prev) : cur;
            s[col * 14 + d * 2 + 1] = cur;
        }
        prev = (m >> 6) & 1;
    }
}

/* A block's colour goes out bit k at phase k; the low nibble is the block's top half. */
static void lores_samples(const uint8_t *row, bool bottom, uint8_t *s)
{
    for (int x = 0; x < WIDTH; x++) {
        const uint8_t b = row[x / 14];
        s[x] = ((bottom ? b >> 4 : b) >> (x & 3)) & 1;
    }
}

/* The aux byte's 7 bits then the main byte's, one sample each. */
static void dhires_samples(const uint8_t *aux, const uint8_t *line, uint8_t *s)
{
    for (int col = 0; col < 40; col++) {
        for (int d = 0; d < 7; d++) {
            s[col * 14 + d] = (aux[col] >> d) & 1;
            s[col * 14 + 7 + d] = (line[col] >> d) & 1;
        }
    }
}

/* Lo-res, with the aux block in a cell's left half: its nibble n shows as colour ROL1(n). */
static void dlores_samples(const uint8_t *aux, const uint8_t *row, bool bottom, uint8_t *s)
{
    for (int x = 0; x < WIDTH; x++) {
        unsigned n = (x % 14 < 7) ? aux[x / 14] : row[x / 14];
        n = (bottom ? n >> 4 : n) & 15;
        if (x % 14 < 7) n = ((n << 1) | (n >> 3)) & 15;
        s[x] = (n >> (x & 3)) & 1;
    }
}

/* aux_text and aux_hgr are NULL for what the mode doesn't show, or if aux RAM couldn't be read. */
static void render(uint8_t *px, uint8_t vm, const uint8_t *text, const uint8_t *hgr,
                   const uint8_t *aux_text, const uint8_t *aux_hgr, pal_t *pal, bool tv)
{
    char_rom_load();
    const bool all_text = vm & Q2E_TEL_VID_TEXT, mixed = vm & Q2E_TEL_VID_MIXED;
    const bool altchar = vm & Q2E_TEL_VID_ALTCHAR;
    uint8_t s[WIDTH];

    for (int y = 0; y < LINES; y++, px += WIDTH) {
        const uint8_t *row = text + a2_text_row_offset(y / 8);
        const uint8_t *aux_row = aux_text ? aux_text + a2_text_row_offset(y / 8) : NULL;
        if (tv && all_text) {   /* colour killer: a //e sends no burst in text, so white on black */
            const uint8_t on = pal_add(pal, 255, 255, 255), off = pal_add(pal, 0, 0, 0);
            for (int col = 0; col < 40; col++) {
                const uint8_t gm = glyph_row(row[col], y & 7, altchar), ga = aux_row ? glyph_row(aux_row[col], y & 7, altchar) : 0;
                for (int d = 0; d < 7; d++) {
                    if (aux_row) {
                        px[col * 14 + d] = (ga >> d) & 1 ? off : on;
                        px[col * 14 + 7 + d] = (gm >> d) & 1 ? off : on;
                    } else {
                        px[col * 14 + d * 2] = px[col * 14 + d * 2 + 1] = (gm >> d) & 1 ? off : on;
                    }
                }
            }
            continue;
        }
        if (tv && mixed && y >= 160) {   /* the burst stays on in mixed mode: text lines fringe like graphics */
            for (int col = 0; col < 40; col++) {
                const uint8_t gm = glyph_row(row[col], y & 7, altchar), ga = aux_row ? glyph_row(aux_row[col], y & 7, altchar) : 0;
                for (int d = 0; d < 7; d++) {
                    if (aux_row) {
                        s[col * 14 + d] = !((ga >> d) & 1);
                        s[col * 14 + 7 + d] = !((gm >> d) & 1);
                    } else {
                        s[col * 14 + d * 2] = s[col * 14 + d * 2 + 1] = !((gm >> d) & 1);
                    }
                }
            }
            ntsc_decode_tv(s, px, 0, pal);
            continue;
        }
        if (all_text || (mixed && y >= 160)) {
            for (int col = 0; aux_row && col < 40; col++) { /* 80 columns: aux, main, 1 sample a dot */
                const uint8_t ga = glyph_row(aux_row[col], y & 7, altchar), gm = glyph_row(row[col], y & 7, altchar);
                for (int d = 0; d < 7; d++) {
                    px[col * 14 + d] = (ga >> d) & 1 ? PAL_TEXT_OFF : PAL_TEXT_ON;
                    px[col * 14 + 7 + d] = (gm >> d) & 1 ? PAL_TEXT_OFF : PAL_TEXT_ON;
                }
            }
            for (int col = 0; !aux_row && col < 40; col++) {
                const uint8_t g = glyph_row(row[col], y & 7, altchar);
                for (int d = 0; d < 7; d++) {
                    const uint8_t c = (g >> d) & 1 ? PAL_TEXT_OFF : PAL_TEXT_ON; /* the ROM is active low */
                    px[col * 14 + d * 2] = c;
                    px[col * 14 + d * 2 + 1] = c;
                }
            }
            continue;
        }
        const int at = a2_hgr_line_offset(y);
        if (aux_hgr) dhires_samples(aux_hgr + at, hgr + at, s);
        else if (hgr) hires_samples(hgr + at, s);
        else if (aux_row && (vm & Q2E_TEL_VID_DHIRES)) dlores_samples(aux_row, row, y & 4, s);
        else lores_samples(row, y & 4, s);
        if (tv) ntsc_decode_tv(s, px, aux_hgr ? 1 : 0, pal);
        else ntsc_decode(s, px, aux_hgr ? 1 : 0);
    }
}

static void put32be(uint8_t *o, uint32_t v)
{
    o[0] = v >> 24; o[1] = v >> 16; o[2] = v >> 8; o[3] = v;
}

static void put32le(uint8_t *o, uint32_t v)
{
    o[0] = v; o[1] = v >> 8; o[2] = v >> 16; o[3] = v >> 24;
}

/* A PNG chunk at o; data may already be in place at o + 8.  Returns its size. */
static size_t png_chunk(uint8_t *o, const char *type, const uint8_t *data, size_t n)
{
    put32be(o, n);
    memcpy(o + 4, type, 4);
    if (data != o + 8) memcpy(o + 8, data, n);
    put32be(o + 8 + n, mz_crc32(0, o + 4, n + 4));
    return n + 12;
}

/* An indexed PNG into out, or 0 if it won't fit in out_cap or there's no memory for it. */
static size_t encode_png(const uint8_t *px, uint8_t *out, size_t out_cap, const pal_t *pal)
{
    static const uint8_t sig[8] = { 0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n' };
    const size_t idat_at = 8 + (12 + 13) + (12 + pal->n * 3);
    if (out_cap < idat_at + 8 + 12) return 0;

    uint8_t *raw = heap_caps_malloc(PNG_RAW, MALLOC_CAP_SPIRAM);
    tdefl_compressor *z = heap_caps_malloc(sizeof(*z), MALLOC_CAP_SPIRAM);
    if (raw && z) {
        /* Each line twice: as it is, then filter "up" of all zeros, which costs nothing. */
        memset(raw, 0, PNG_RAW);
        for (int y = 0; y < LINES; y++) {
            memcpy(raw + y * 2 * (WIDTH + 1) + 1, px + y * WIDTH, WIDTH);
            raw[(y * 2 + 1) * (WIDTH + 1)] = 2;
        }
        size_t in_len = PNG_RAW, z_len = out_cap - idat_at - 8 - 12;
        tdefl_init(z, NULL, NULL, TDEFL_WRITE_ZLIB_HEADER | 4);
        if (tdefl_compress(z, raw, &in_len, out + idat_at + 8, &z_len, TDEFL_FINISH) == TDEFL_STATUS_DONE) {
            uint8_t ihdr[13] = { 0, 0, 0, 0, 0, 0, 0, 0, 8, 3, 0, 0, 0 }; /* 8 bit, palette */
            uint8_t plte[PAL_MAX * 3];
            put32be(ihdr, WIDTH);
            put32be(ihdr + 4, HEIGHT);
            for (int n = 0; n < pal->n; n++) memcpy(plte + n * 3, pal->rgb[n], 3);

            uint8_t *o = out;
            memcpy(o, sig, 8);
            o += 8;
            o += png_chunk(o, "IHDR", ihdr, sizeof ihdr);
            o += png_chunk(o, "PLTE", plte, pal->n * 3);
            o += png_chunk(o, "IDAT", o + 8, z_len);
            /* Leave room for IEND before claiming the buffer is a PNG. */
            if ((size_t)(o - out) + 12 <= out_cap) {
                o += png_chunk(o, "IEND", o + 8, 0);
                heap_caps_free(z);
                heap_caps_free(raw);
                return (size_t)(o - out);
            }
        }
    }
    heap_caps_free(z);
    heap_caps_free(raw);
    return 0;
}

/* 8-bit palette BMP, bottom-up.  BMP_SIZE bytes. */
static void encode_bmp(const uint8_t *px, uint8_t *out, const pal_t *pal)
{
    memset(out, 0, BMP_HEAD);
    out[0] = 'B'; out[1] = 'M';
    put32le(out + 2, BMP_SIZE);
    put32le(out + 10, BMP_HEAD);
    put32le(out + 14, 40);
    put32le(out + 18, WIDTH);
    put32le(out + 22, HEIGHT);
    out[26] = 1;
    out[28] = 8;
    put32le(out + 34, WIDTH * HEIGHT);
    put32le(out + 46, pal->n);
    for (int n = 0; n < pal->n; n++) {
        uint8_t *e = out + 54 + n * 4;
        e[0] = pal->rgb[n][2]; e[1] = pal->rgb[n][1]; e[2] = pal->rgb[n][0];
    }
    for (int y = 0; y < HEIGHT; y++)
        memcpy(out + BMP_HEAD + y * WIDTH, px + (LINES - 1 - y / 2) * WIDTH, WIDTH);
}

esp_err_t a2_screencap_take(a2_screencap_t *c)
{
    return a2_screencap_take_ex(c, false);
}

esp_err_t a2_screencap_take_ex(a2_screencap_t *c, bool tv)
{
    memset(c, 0, sizeof(*c));
    pal_t *pal = heap_caps_malloc(sizeof *pal, MALLOC_CAP_SPIRAM);
    if (!pal) return ESP_ERR_NO_MEM;
    pal_init(pal);

    a2_status_t st = {0};
    a2_get_status(&st);
    const uint8_t vm = st.video_mode;
    const bool text_mode = vm & Q2E_TEL_VID_TEXT, mixed = vm & Q2E_TEL_VID_MIXED;
    const bool hires = !text_mode && (vm & Q2E_TEL_VID_HIRES);
    /* With 80STORE on, PAGE2 picks main or aux for the CPU; the display stays on page 1. */
    const bool page2 = (vm & Q2E_TEL_VID_PAGE2) && !(vm & Q2E_TEL_VID_80STORE);
    c->video_mode = vm;
    c->ddr_ready = st.ddr_ready;
    const bool col80 = vm & Q2E_TEL_VID_COL80, dbl = col80 && (vm & Q2E_TEL_VID_DHIRES);
    const bool want_aux_text = col80 && (text_mode || mixed || (dbl && !hires)), want_aux_hgr = dbl && hires;

    uint8_t *hgr = hires ? heap_caps_malloc(8192, MALLOC_CAP_SPIRAM) : NULL;
    uint8_t *aux_hgr = want_aux_hgr ? heap_caps_malloc(8192, MALLOC_CAP_SPIRAM) : NULL;
    uint8_t *px = heap_caps_malloc(WIDTH * LINES, MALLOC_CAP_SPIRAM);
    uint8_t *out = heap_caps_malloc(BMP_SIZE, MALLOC_CAP_SPIRAM);
    c->text = heap_caps_malloc(1024, MALLOC_CAP_SPIRAM);
    c->aux_text = want_aux_text ? heap_caps_malloc(1024, MALLOC_CAP_SPIRAM) : NULL;

    esp_err_t err = ESP_ERR_NO_MEM;
    if (px && out && c->text && (hgr || !hires)) {
        err = a2_read_vram(a2_text_base(page2), c->text, 1024);
        if (err == ESP_OK && hires) err = a2_read_vram(a2_hgr_base(page2), hgr, 8192);
    }
    if (err == ESP_OK) {
        const uint16_t text_at = a2_text_base(page2), hgr_at = a2_hgr_base(page2);
        esp_err_t aux_err = ESP_OK;
        if (c->aux_text && (aux_err = a2_read_aux(text_at, c->aux_text, 1024)) != ESP_OK) {
            ESP_LOGW(TAG, "aux text read failed: %s (capture is partial: main memory only)", esp_err_to_name(aux_err));
            heap_caps_free(c->aux_text);
            c->aux_text = NULL;
        }
        if (aux_hgr && a2_read_aux(hgr_at, aux_hgr, 8192) != ESP_OK) {
            heap_caps_free(aux_hgr);
            aux_hgr = NULL;
        }
        c->partial = (want_aux_text && !c->aux_text) || (want_aux_hgr && !aux_hgr);
        render(px, vm, c->text, hgr, c->aux_text, aux_hgr, pal, tv);
        c->len = encode_png(px, out, BMP_SIZE, pal);
        c->png = c->len != 0;
        if (!c->png) {
            encode_bmp(px, out, pal);
            c->len = BMP_SIZE;
        }
        c->data = out;
        out = NULL;
    } else {
        ESP_LOGE(TAG, "capture failed: %s", esp_err_to_name(err));
    }
    heap_caps_free(pal);
    heap_caps_free(out);
    heap_caps_free(px);
    heap_caps_free(hgr);
    heap_caps_free(aux_hgr);
    if (err != ESP_OK) a2_screencap_free(c);
    return err;
}

void a2_screencap_free(a2_screencap_t *c)
{
    heap_caps_free(c->data);
    heap_caps_free(c->text);
    heap_caps_free(c->aux_text);
    c->data = NULL;
    c->text = NULL;
    c->aux_text = NULL;
}

void a2_screencap_text_row(const a2_screencap_t *c, int row, char *out)
{
    if (!c || !c->text || row < 0 || row >= 24) {   /* a failed capture leaves text NULL */
        if (out) out[0] = '\0';
        return;
    }
    const uint8_t *r = c->text + a2_text_row_offset(row);
    const uint8_t *a = c->aux_text ? c->aux_text + a2_text_row_offset(row) : NULL;
    char *o = out;
    for (int x = 0; x < 40; x++) {
        for (int k = a ? 0 : 1; k < 2; k++) {
            const uint8_t ch = (k ? r[x] : a[x]) & 0x7F;
            *o++ = ch < 0x20 ? ch + 0x40 : ch;
        }
    }
    *o = '\0';
}

static esp_err_t write_file(const char *path, const uint8_t *data, size_t len)
{
    FILE *f = fopen(path, "wb");
    if (!f) return ESP_FAIL;
    const size_t n = fwrite(data, 1, len, f);
    const int closed = fclose(f);
    return (n == len && closed == 0) ? ESP_OK : ESP_FAIL;
}

esp_err_t a2_screencap_save(const a2_screencap_t *c, const char *dir, char *path_out, size_t path_len)
{
    if (!c || !c->data || c->len == 0) return ESP_ERR_INVALID_STATE;  /* nothing was captured */
    if (!dir || !dir[0]) dir = "/sdcard/captures";
    if (mkdir(dir, 0777) != 0 && errno != EEXIST) {
        ESP_LOGE(TAG, "can't create %s (%d)", dir, errno);
        return ESP_FAIL;
    }
    const char *ext = c->png ? "png" : "bmp";

    /* Timestamped from the RTC when its time is valid, numbered otherwise; never over an older capture. */
    char stem[80] = "screen";
    char dt[24];
    bool osf = true;
    int y, mo, d, h, mi, sec;
    if (rtc_get_info(dt, sizeof dt, NULL, &osf) == ESP_OK && !osf &&
        sscanf(dt, "%d-%d-%d %d:%d:%d", &y, &mo, &d, &h, &mi, &sec) == 6) {
        snprintf(stem, sizeof stem, "screen_%04d%02d%02d_%02d%02d%02d", y, mo, d, h, mi, sec);
    }

    /* Bounded: a `dir` long enough that snprintf truncates before the counter
     * turned this into an infinite loop on a file that already existed. */
    char path[192];
    unsigned n = 0;
    for (;; n++) {
        const int w = n == 0 ? snprintf(path, sizeof path, "%s/%s.%s", dir, stem, ext)
                             : snprintf(path, sizeof path, "%s/%s_%u.%s", dir, stem, n, ext);
        if (w < 0 || (size_t)w >= sizeof path) {
            ESP_LOGE(TAG, "capture path too long for %s", dir);
            return ESP_ERR_INVALID_SIZE;
        }
        if (access(path, F_OK) != 0) break;
        if (n >= 9999) {
            ESP_LOGE(TAG, "no free capture name in %s", dir);
            return ESP_ERR_NO_MEM;
        }
    }
    esp_err_t err = write_file(path, c->data, c->len);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "can't write %s", path);
        return err;
    }
    if (path_out && path_len) snprintf(path_out, path_len, "%s", path);

    char latest[192];
    snprintf(latest, sizeof latest, "%s/latest.%s", dir, c->png ? "bmp" : "png");
    unlink(latest); /* only one latest image, whichever format this one is */
    snprintf(latest, sizeof latest, "%s/latest.%s", dir, ext);
    err = write_file(latest, c->data, c->len);

    snprintf(latest, sizeof latest, "%s/latest.txt", dir);
    FILE *f = fopen(latest, "w");
    if (f) {
        char row[A2_SCREEN_ROW];
        for (int line = 0; line < 24; line++) {
            a2_screencap_text_row(c, line, row);
            fprintf(f, "%s\n", row);
        }
        fclose(f);
    }
    return err;
}
