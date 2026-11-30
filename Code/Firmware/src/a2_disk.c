/*
 * a2_disk.c - Apple //e Disk Storage & SPI Streaming Manager
 *
 * Implements:
 *  - MicroSD images in /sdcard/Disks/
 *  - Persistent drive configuration in /sdcard/A2CONFIG.TXT
 *  - Slot 6 Disk II 5.25" WOZ upload into DDR3 Region 1 over 28.6 MHz SPI
 *  - Slot 7 ProDOS Hard Disk 32 MB block read/write across SPI
 */
#include <ctype.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>
#include "esp_log.h"
#include "esp_err.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/semphr.h"

#include "a2_disk.h"
#include "a2_screencap.h"
#include "a2_web_input.h"
#include "rtc_test.h"
#include "sd_test.h"
#include "splash_hgr.h"
#include "a2_rom.h"
#include "splash_fb.h"
#include "font8x8.h"
#include "esp_heap_caps.h"
#include "fw_version.h"
#include "splash_store.h"
#include "q2e_protocol.h"
#include "q2e_cards_cfg.h"
#include "usb_host.h"
#include "boards_pins.h"
#include "qrcodegen.h"
#include "board_cfg.h"
#include "q2e_video.h"

static const char *TAG = "copper_disk";

/* A2CONFIG.TXT keys, in a2_disk_index() order. */
#define Q2E_STR_(x) #x
#define Q2E_STR(x) Q2E_STR_(x)
static const char *const k_drive_key[4] = {
    Q2E_SLOT_DISK2     ? ("S" Q2E_STR(Q2E_SLOT_DISK2)     "D1") : "S6D1",
    Q2E_SLOT_DISK2     ? ("S" Q2E_STR(Q2E_SLOT_DISK2)     "D2") : "S6D2",
    Q2E_SLOT_PRODOS_HD ? ("S" Q2E_STR(Q2E_SLOT_PRODOS_HD) "D1") : "S7D1",
    Q2E_SLOT_PRODOS_HD ? ("S" Q2E_STR(Q2E_SLOT_PRODOS_HD) "D2") : "S7D2",
};

#define CONFIG_PATH "/sdcard/A2CONFIG.TXT"

/* What a2_disk_mount accepts, per slot.  Slot 6 streams the file as a WOZ 1/2
 * bitstream into DDR3 Region 1, and the chunk offsets are 20 bits wide, so
 * nothing over 1 MB is addressable.  Slot 7 serves raw 512-byte blocks to a
 * 16-bit block counter in prodos_hd.v, so 65,535 blocks is the ceiling.  Both
 * used to accept anything and stream garbage; mount now rejects it instead. */
#define WOZ_MAX_BYTES (1 << 20)
#define HD_MAX_BLOCKS 65535

/* The Web UI refreshes its disk pane when it sees these two lines in the console
 * stream (Code/Web/src/protocol.js: LOG_DRIVES_MOUNTED / LOG_DRIVES_CHANGED).
 * There is no "drives changed" API event, so this is the signal: change the text
 * on both sides or that pane goes stale. */
#define LOG_DRIVES_MOUNTED "A2 drives mounted"
#define LOG_DRIVES_CHANGED "A2 drives changed"

static a2_disk_status_t s_status = {0};
static StaticSemaphore_t s_disk_mux_buf, s_cfg_mux_buf, s_hd_mux_buf;
static SemaphoreHandle_t s_disk_mux = NULL;
static SemaphoreHandle_t s_cfg_mux = NULL;  /* A2CONFIG.TXT: its own lock, since mount/unmount save while holding s_disk_mux */
static FILE *s_hd_files[2] = {NULL, NULL};
static SemaphoreHandle_t s_hd_mux = NULL; /* s_hd_files & s_hd_target_path: the SPI task reads blocks while others unmount */
static portMUX_TYPE s_mux_init_lock = portMUX_INITIALIZER_UNLOCKED;

static void disk_mux_ensure(void)
{
    if (s_disk_mux && s_hd_mux && s_cfg_mux) return;
    portENTER_CRITICAL(&s_mux_init_lock);
    if (!s_disk_mux) s_disk_mux = xSemaphoreCreateMutexStatic(&s_disk_mux_buf);
    if (!s_hd_mux)   s_hd_mux   = xSemaphoreCreateMutexStatic(&s_hd_mux_buf);
    if (!s_cfg_mux)  s_cfg_mux  = xSemaphoreCreateMutexStatic(&s_cfg_mux_buf);
    portEXIT_CRITICAL(&s_mux_init_lock);
}
static char  s_hd_paths[2][160] = {"", ""};
static char  s_hd_target_path[2][160] = {"", ""};
static bool  s_hd_ro[2] = {false, false};
static volatile bool    s_hd_ctrl_dirty = true;
static volatile uint8_t s_hd_wb_active_mask = 0;
static bool  s_splash_on = false;   /* SPLASH= in A2CONFIG.TXT; off is the authentic boot */
static bool  s_restoring = false;   /* a2_disk_init is mounting what A2CONFIG.TXT names */

/* Replace a file with a freshly written one, keeping the old copy until the new
 * one is in place.  FatFs refuses to rename onto an existing name, so the old
 * file has to move aside first -- and it must move back if the rename fails,
 * or a full card costs the user the file. */
static bool replace_file(const char *tmp, const char *dest, const char *bak)
{
    unlink(bak);
    const bool had_old = rename(dest, bak) == 0;
    if (rename(tmp, dest) != 0) {
        if (had_old) {
            rename(bak, dest);
        } else {
            /* No old copy to move aside, so the rename could only have been
             * refused by an existing destination: replace it and try once more. */
            unlink(dest);
            if (rename(tmp, dest) == 0) return true;
        }
        unlink(tmp);
        return false;
    }
    if (had_old) unlink(bak);
    return true;
}

static void a2_disk_save_config(void)
{
    /* Mid-restore, the drives not mounted yet would be saved as empty, and a reset
     * in that window (a second or two of WOZ upload) lost them for good. */
    if (s_restoring) return;
    if (s_cfg_mux && xSemaphoreTake(s_cfg_mux, pdMS_TO_TICKS(2000)) != pdTRUE) {
        ESP_LOGE(TAG, "%s is busy: save skipped", CONFIG_PATH);
        return;
    }
    /* Written beside the target and renamed: fopen(..., "w") truncated the real
     * file, so a power cut mid-write left an empty config and no mounted drives. */
    static const char k_tmp[] = CONFIG_PATH ".tmp";
    static const char k_bak[] = CONFIG_PATH ".bak";
    FILE *f = fopen(k_tmp, "w");
    if (!f) {
        ESP_LOGE(TAG, "Failed to open %s for writing", k_tmp);
        if (s_cfg_mux) xSemaphoreGive(s_cfg_mux);
        return;
    }
    fprintf(f, "# Apple //e Drive Configuration\n");
    fprintf(f, "# Managed automatically - edits take effect on next reboot\n");
    for (int i = 0; i < 4; i++)
        fprintf(f, "%s=%s\n", k_drive_key[i], s_status.mounted[i] ? s_status.path[i] : "");
    fprintf(f, "SPLASH=%d\n", s_splash_on ? 1 : 0);
    bool ok = fflush(f) == 0;
    ok = fclose(f) == 0 && ok;
    if (ok) ok = replace_file(k_tmp, CONFIG_PATH, k_bak);
    if (s_cfg_mux) xSemaphoreGive(s_cfg_mux);
    if (ok) ESP_LOGI(TAG, "Saved drive configuration to %s", CONFIG_PATH);
    else ESP_LOGE(TAG, "Could not save %s", CONFIG_PATH);
}

static portMUX_TYPE s_ctrl_mux = portMUX_INITIALIZER_UNLOCKED;
static uint8_t s_ctrl_pkt_snap[8] = { Q2E_CMD_DISK_CTRL, 0, 0x03, 0, 0, 0, 0, 0 };

static void a2_disk_build_control_pkt(uint8_t payload[8])
{
    payload[0] = Q2E_CMD_DISK_CTRL; // cmd 0x20: disk control / status register
    payload[1] = (s_status.mounted[0] ? 1 : 0) | (s_status.mounted[1] ? 2 : 0); // legacy floppy present (FPGA uses 0x30)
    payload[2] = 0x03; // legacy floppy writable (FPGA uses 0x30 Q2E_DSK_UP_FLAG_RO)
    payload[3] = (s_status.mounted[2] ? 1 : 0) | (s_status.mounted[3] ? 2 : 0) |
                 (s_hd_ro[0] ? 4 : 0) | (s_hd_ro[1] ? 8 : 0); // hd_present[1:0] | hd_ro[3:2]
    payload[4] = s_status.blocks[0] & 0xFF;
    payload[5] = (s_status.blocks[0] >> 8) & 0xFF;
    payload[6] = s_status.blocks[1] & 0xFF;
    payload[7] = (s_status.blocks[1] >> 8) & 0xFF;
}

static esp_err_t a2_disk_send_control(void)
{
    uint8_t payload[8];
    a2_disk_build_control_pkt(payload);
    portENTER_CRITICAL(&s_ctrl_mux);
    memcpy(s_ctrl_pkt_snap, payload, sizeof s_ctrl_pkt_snap);
    s_hd_ctrl_dirty = true;
    portEXIT_CRITICAL(&s_ctrl_mux);
    return a2_send_raw_packet(payload, sizeof payload);
}

bool a2_disk_ctrl_resend_due(uint8_t out_pkt[8])
{
    static int64_t last_sent_us = 0;
    const int64_t now = esp_timer_get_time();
    if (!s_hd_ctrl_dirty && (now - last_sent_us) < 5000000LL) return false;
    portENTER_CRITICAL(&s_ctrl_mux);
    memcpy(out_pkt, s_ctrl_pkt_snap, sizeof s_ctrl_pkt_snap);
    s_hd_ctrl_dirty = false;
    portEXIT_CRITICAL(&s_ctrl_mux);
    last_sent_us = now;
    return true;
}

/* Eject a drive.  Two traps here:
 *  - the FPGA only acts on a Q2E_CMD_WOZ_CHUNK frame when byte 5 (count) is
 *    non-zero, so a zero-count frame with the BAD flag is silently dropped and
 *    the drive stayed "present" (the ROM kept booting the stale image);
 *  - the store pairs bytes into DDR3 words and carries a half-word between
 *    frames (up_hold/up_have).  An ODD byte count leaves that pairing shifted,
 *    so the *next* upload lands one byte off and the image is garbage.
 * So: an even count, two zero bytes, at a high address outside any image. */
static esp_err_t a2_disk_eject_woz(int drive)
{
    uint8_t payload[9];
    payload[0] = Q2E_CMD_WOZ_CHUNK;
    payload[1] = (uint8_t)(drive & 1);
    payload[2] = 0xF0;                /* base 0x0FFFF0: past any 1 MB image */
    payload[3] = 0xFF;
    payload[4] = 0x0F;
    payload[5] = 2;                   /* even, or the next upload loses a byte */
    payload[6] = Q2E_DSK_UP_FLAG_BAD; /* up_bad (eject drive) */
    payload[7] = 0;
    payload[8] = 0;
    return a2_send_raw_packet(payload, sizeof payload);
}

/* ---- Boot splash, CPU held in reset: mixed hi-res artwork (tools/gen_splash.py)
 * above four text rows for the drive config.  PRD 18.2 decision 30. ---- */
static const uint8_t BAR_GREEN[2] = { 0x2A, 0x55 }, BAR_ORANGE[2] = { 0xAA, 0xD5 }, BAR_BLUE[2] = { 0xD5, 0xAA };

static bool s_splash = false;

/* The artwork actually streamed: the custom file from SPIFFS, or a copy of the
 * built-in src/splash_hgr.h when no file is present.  Filled by
 * splash_art_load() during a2_disk_init(). */
static uint8_t s_art[SPLASH_ART_BYTES];
static bool s_art_loaded, s_art_custom;

static const uint8_t *art_row(int y)
{
    return s_art + (size_t)y * SPLASH_ART_W;
}

static bool splash_art_load(void)
{
    const bool custom = splash_store_init() && splash_store_read(s_art, sizeof s_art);
    if (!custom) {
        for (int y = 0; y < SPLASH_H; y++) memcpy(s_art + (size_t)y * SPLASH_ART_W, splash_hgr[y], SPLASH_ART_W);
    }
    s_art_loaded = true;
    s_art_custom = custom;
    ESP_LOGI(TAG, "Splash artwork: %s", custom ? "custom (/spiffs/splash.hgr)" : "built-in");
    return custom;
}

const uint8_t *a2_disk_splash_art(void)
{
    if (!s_art_loaded) splash_art_load();
    return s_art;
}

size_t a2_disk_splash_fb_rle(const uint8_t **pal, size_t *pal_bytes, const uint8_t **rle)
{
    if (pal) *pal = &splash_fb_pal[0][0];
    if (pal_bytes) *pal_bytes = sizeof splash_fb_pal;
    if (rle) *rle = splash_fb_rle;
    return sizeof splash_fb_rle;
}

/* The queue fills in a burst of rows, and a lost row shows as a line of random RAM. */
static void splash_send(const uint8_t *pkt, size_t len)
{
    for (int i = 0; i < 20 && a2_send_raw_packet(pkt, len) != ESP_OK; i++) {
        ESP_LOGW(TAG, "Splash queue full, retrying");
    }
}

static void splash_write(uint16_t addr, const uint8_t *bytes)
{
    uint8_t pkt[4 + 40] = { Q2E_CMD_SPLASH_DATA, addr & 0xFF, addr >> 8, 40 };
    memcpy(&pkt[4], bytes, 40);
    splash_send(pkt, sizeof pkt);
}

/* ---- The 720 x 480 splash (tools/gen_splash_fb.py), when the FPGA image has
 * the framebuffer: composed here in PSRAM, sent into DDR3 once, then only the
 * lines that change.  Pixel (x, y) is byte x of line y; a line is 512 words
 * from word y * 512, and a chunk may not cross a 256-word boundary (the FPGA
 * adds the offset in 8 bits). ---- */
static uint8_t *s_fb;          /* NULL: the hi-res splash is in use */
static StaticSemaphore_t s_fb_mux_buf;
static SemaphoreHandle_t s_fb_mux;
static portMUX_TYPE s_fb_init_mux = portMUX_INITIALIZER_UNLOCKED;
static char s_splash_disk[40] = "";
static char s_splash_net[32] = "CONNECTING...";
static char s_splash_time[32] = "";

static void fb_lock(void)
{
    if (!s_fb_mux) {
        portENTER_CRITICAL(&s_fb_init_mux);
        if (!s_fb_mux) s_fb_mux = xSemaphoreCreateRecursiveMutexStatic(&s_fb_mux_buf);
        portEXIT_CRITICAL(&s_fb_init_mux);
    }
    if (s_fb_mux) xSemaphoreTakeRecursive(s_fb_mux, portMAX_DELAY);
}

static void fb_unlock(void)
{
    if (s_fb_mux) xSemaphoreGiveRecursive(s_fb_mux);
}

static void fb_send_lines(int y0, int y1)
{
    for (int y = y0; y < y1; y++) {
        for (int w = 0; w < FB_W / 2; ) {
            const uint32_t word = (uint32_t)y * 512 + w;
            int n = 256 - (word & 255);
            if (n > 28) n = 28;
            if (n > FB_W / 2 - w) n = FB_W / 2 - w;
            uint8_t pkt[8 + 56] = { Q2E_CMD_HD_CHUNK, 0, (word >> 8) & 0xFF, word >> 16, word & 0xFF, n,
                                    Q2E_HD_FLAG_FB, 0 };
            memcpy(&pkt[8], s_fb + (size_t)y * FB_W + 2 * w, 2 * n);   /* word = {p1, p0}, low byte first */
            splash_send(pkt, 8 + 2 * n);
            w += n;
        }
    }
}

static void fb_rect(int x, int y, int w, int h, uint8_t c)
{
    for (int r = y; r < y + h; r++) memset(s_fb + (size_t)r * FB_W + x, c, w);
}

static void fb_dot(int cx, int cy, int r, uint8_t col)
{
    const int r2 = r * r;
    for (int dy = -r; dy <= r; dy++) {
        for (int dx = -r; dx <= r; dx++) {
            if (dx * dx + dy * dy <= r2) {
                const int x = cx + dx, y = cy + dy;
                if (x >= 0 && x < FB_W && y >= 0 && y < FB_H)
                    s_fb[(size_t)y * FB_W + x] = col;
            }
        }
    }
}

/* Status row: three icons and nothing else — Wi-Fi, the NTP clock, and the turbo
 * bolt.  Each carries its state in its colour: green good / 1.023 MHz, orange
 * pending / 3.58 MHz, red failed / 7.16 MHz.  No labels, no dots, no rate text;
 * the disk reports on the drive lines below.  All drawn at 2x, 20 px tall, so
 * they share a baseline with the old text row. */
static const uint16_t s_wifi_icon[10] = {
    0x1FE, 0x201, 0x000, 0x0FC, 0x102, 0x000, 0x078, 0x000, 0x030, 0x030,
};
static const uint16_t s_ntp_icon[10] = {
    0x030, 0x0FC, 0x1A6, 0x122, 0x323, 0x3E3, 0x102, 0x186, 0x0FC, 0x030,
};
static const uint16_t s_bolt[10] = {     /* 7 wide */
    0x01C, 0x00E, 0x00E, 0x07F, 0x038, 0x01C, 0x01C, 0x00E, 0x006, 0x002,
};
static const uint16_t s_gamepad_icon[10] = {
    0x0FC, 0x17A, 0x231, 0x37B, 0x3FF, 0x3FF, 0x3CF, 0x387, 0x303, 0x000,
};
static const uint16_t s_keyboard_icon[10] = {
    0x000, 0x3FF, 0x355, 0x3FF, 0x2AB, 0x3FF, 0x23D, 0x3FF, 0x000, 0x000,
};
static const uint16_t s_mouse_icon[10] = {
    0x030, 0x0FC, 0x1B6, 0x1B6, 0x1FE, 0x1FE, 0x1FE, 0x1FE, 0x0FC, 0x000,
};
static const uint16_t s_dbg_icon[10] = {     /* hardware debugger (bug) */
    0x084, 0x078, 0x17A, 0x0FC, 0x37B, 0x0FC, 0x0FC, 0x17A, 0x279, 0x030,
};

enum {
    FB_WIFI_X  = FB_LABEL_X,
    FB_NTP_X   = FB_LABEL_X + 40,
    FB_CPU_X   = FB_LABEL_X + 80,
    FB_GP_X    = FB_LABEL_X + 120,
    FB_KBD_X   = FB_LABEL_X + 160,
    FB_MOUSE_X = FB_LABEL_X + 200,
    FB_DBG_X   = FB_LABEL_X + 240,
    FB_ICON_Y  = FB_STATUS_Y - 2,        /* 20 px tall against 16 px text */
};

/* Each row is a bitmask, bit 0 = leftmost pixel, drawn as 2 x 2 blocks. */
static void fb_glyph(int x, int y, const uint16_t *rows, int w, uint8_t col)
{
    for (int r = 0; r < 10; r++)
        for (int b = 0; b < w; b++)
            if ((rows[r] >> b) & 1u) fb_rect(x + 2 * b, y + 2 * r, 2, 2, col);
}

static void fb_update_icon(int x, int y, const uint16_t rows[10], uint8_t col)
{
    if (!s_fb) return;
    fb_rect(x - 2, y - 2, 10 * 2 + 4, 10 * 2 + 4, FB_BLACK);
    fb_glyph(x, y, rows, 10, col);
    fb_send_lines(y - 2, y + 10 * 2 + 2);
}

static void splash_dot_wifi(uint8_t col)
{
    fb_update_icon(FB_WIFI_X, FB_ICON_Y, s_wifi_icon, col);
}

static void splash_dot_ntp(uint8_t col)
{
    fb_update_icon(FB_NTP_X, FB_ICON_Y, s_ntp_icon, col);
}

static void splash_dot_usb(bool gamepad, bool keyboard, bool mouse, bool fault)
{
    fb_update_icon(FB_GP_X,    FB_ICON_Y, s_gamepad_icon,  fault ? FB_RED : (gamepad  ? FB_GREEN : FB_DARK_GREY));
    fb_update_icon(FB_KBD_X,   FB_ICON_Y, s_keyboard_icon, fault ? FB_RED : (keyboard ? FB_GREEN : FB_DARK_GREY));
    fb_update_icon(FB_MOUSE_X, FB_ICON_Y, s_mouse_icon,    fault ? FB_RED : (mouse    ? FB_GREEN : FB_DARK_GREY));
}

/* Text in font8x8 (public domain, font8x8.h), uppercase, 2x: no Apple ROM in the firmware. */
static void fb_text(int x, int y, const char *s, uint8_t fg)
{
    for (; *s; s++, x += 14) {
        const uint8_t *glyph = font8x8_basic[toupper((unsigned char)*s) & 0x7F];
        for (int r = 0; r < 8; r++)
            for (int d = 0; d < 7; d++)
                if ((glyph[r] >> d) & 1) fb_rect(x + 2 * d, y + 2 * r, 2, 2, fg);
    }
}

/* CPU speed: a lightning bolt in the status row, coloured like the hardware LED
 * map (green 1.023 MHz, orange 3.58, red 7.16).  Icon only, like the other two:
 * the colour is the whole message, and the exact rate is on the console, the Web
 * UI and in the log line below.  The value is the one Copper is holding the FPGA
 * to (it resends until the echo matches), so a splash drawn in the first frames
 * of a boot still shows what the machine will run at; an image without the 0x49
 * register is a fixed 1.023 MHz and shows green. */
static void fb_cpu_speed(const a2_status_t *st)
{
    static const uint8_t col[3] = { FB_GREEN, FB_ORANGE, FB_RED };
    static const char *const rate[3] = { "1.023", "3.58", "7.16" };
    uint8_t spd = st->spd_present ? (a2_speed_wanted() & Q2E_SPD_MASK) : 0;
    if (spd > 2) spd = 0;

    fb_glyph(FB_CPU_X, FB_ICON_Y, s_bolt, 7, col[spd]);
    ESP_LOGI(TAG, "Splash: CPU %s MHz (%s)%s", rate[spd], spd == 0 ? "green" : spd == 1 ? "orange" : "red",
             st->spd_present ? "" : ", image has no speed register");
}

static bool splash_dbg_active(const a2_status_t *st)
{
#ifdef Q2E_DEBUGGER
    return st && st->image_developer;
#else
    (void)st;
    return false;
#endif
}

/* The footer: shortform release tag + uppercase profile (+ (BASE) if custom)
 * + MOD (yellow) when runtime overrides differ from profile defaults + DBG (violet)
 * when hardware debugger is active.  Clamped to 44 chars so long names never overflow. */
static void fb_footer(bool developer)
{
    char prof[32], base[24], left[96];
    snprintf(prof, sizeof prof, "%s", Q2E_PROFILE_NAME);
    for (char *p = prof; *p; p++) *p = toupper((unsigned char)*p);

#if defined(Q2E_PROFILE_CUSTOM) && Q2E_PROFILE_CUSTOM && defined(Q2E_PROFILE_BASE)
    if (Q2E_PROFILE_BASE[0]) {
        snprintf(base, sizeof base, "%s", Q2E_PROFILE_BASE);
        for (char *p = base; *p; p++) *p = toupper((unsigned char)*p);
        snprintf(left, sizeof left, "%s %s (%s)", FW_VERSION_SHORT, prof, base);
    } else {
        snprintf(left, sizeof left, "%s %s", FW_VERSION_SHORT, prof);
    }
#else
    (void)base;
    snprintf(left, sizeof left, "%s %s", FW_VERSION_SHORT, prof);
#endif

    const bool mod = board_cfg_has_overrides();
    const int badge_chars = (mod ? 4 : 0) + (developer ? 4 : 0);
    const int max_left = 44 - badge_chars;
    if ((int)strlen(left) > max_left && max_left > 0) left[max_left] = '\0';

    fb_text(FB_LABEL_X, FB_FOOT_Y, left, FB_FRAME);
    int x = FB_LABEL_X + 14 * ((int)strlen(left) + 1);
    if (mod) {
        fb_text(x, FB_FOOT_Y, "MOD", FB_YELLOW);
        x += 14 * 4;
    }
    if (developer) {
        fb_text(x, FB_FOOT_Y, "DBG", FB_VIOLET);
    }
    ESP_LOGI(TAG, "Splash footer: %s%s%s", left, mod ? " MOD" : "", developer ? " DBG" : "");
}

/* A QR code in the clear zone, fitted to the version-2 box the layout leaves
 * (a longer payload gets smaller modules), and up to three centred lines.
 * If payload is NULL or empty, the QR code area renders a solid white fill placeholder. */
static void fb_qr_box(const char *payload, const char *const lines[3])
{
    static uint8_t qr[qrcodegen_BUFFER_LEN_FOR_VERSION(4)], tmp[sizeof qr];
    const int box = 29 * FB_QR_MOD, bottom = FB_IP_Y + 3 * FB_TXT_DY;
    fb_rect(FB_CLEAR_X, FB_QR_Y, FB_W - FB_CLEAR_X, bottom - FB_QR_Y, FB_BLACK);
    if (payload && payload[0] && qrcodegen_encodeText(payload, tmp, qr, qrcodegen_Ecc_LOW, 1, 4, qrcodegen_Mask_AUTO, true)) {
        const int n = qrcodegen_getSize(qr), m = box / (n + 4);
        const int x0 = FB_QR_X + (box - m * (n + 4)) / 2;
        for (int my = -2; my < n + 2; my++)
            for (int mx = -2; mx < n + 2; mx++)
                fb_rect(x0 + m * (mx + 2), FB_QR_Y + m * (my + 2), m, m,
                        qrcodegen_getModule(qr, mx, my) ? FB_BLACK : FB_WHITE);
    } else {
        /* Placeholder: solid white fill box so it won't look empty before Wi-Fi connects */
        fb_rect(FB_QR_X, FB_QR_Y, box, box, FB_WHITE);
    }
    for (int i = 0; i < 3; i++)
        if (lines[i]) fb_text(FB_QR_X + (box - 14 * (int)strlen(lines[i])) / 2, FB_IP_Y + FB_TXT_DY * i,
                              lines[i], FB_WHITE);
    fb_send_lines(FB_QR_Y, bottom);
}

/* The framebuffer splash, if the FPGA has one and the artwork is not a custom
 * hi-res picture from the Web UI.  False: use the hi-res splash. */
static void fb_send_palette(void);

static bool fb_start(void)
{
    if (s_art_custom) return false;
    a2_status_t st = { 0 };
    for (int i = 0; i < 40; i++) {      /* telemetry, and the DDR3 self-test done (the FPGA is up first) */
        a2_get_status(&st);
        if (st.tel_valid && st.ddr_ready) break;
        vTaskDelay(pdMS_TO_TICKS(50));
    }
    if (!st.tel_valid || !st.ddr_ready || !st.fb_present) return false;
    fb_lock();
    s_fb = heap_caps_malloc(FB_W * FB_H, MALLOC_CAP_SPIRAM);
    if (!s_fb) { fb_unlock(); return false; }
    const int64_t t0 = esp_timer_get_time();
    for (size_t i = 0, o = 0; i + 1 < sizeof splash_fb_rle && o < FB_W * FB_H; i += 2) {
        const size_t n = splash_fb_rle[i];
        memset(s_fb + o, splash_fb_rle[i + 1], n);
        o += n;
    }
    const bool dbg_on = splash_dbg_active(&st);
    fb_footer(dbg_on);

    /* 1. Status row: Wi-Fi, NTP and turbo, icons only.  Each starts amber/pending;
     * the CPU bolt takes the speed's colour (green 1.023, orange 3.58, red 7.16). */
    fb_glyph(FB_WIFI_X, FB_ICON_Y, s_wifi_icon, 10, FB_YELLOW);
    fb_glyph(FB_NTP_X, FB_ICON_Y, s_ntp_icon, 10, FB_YELLOW);

    /* 2b. CPU speed: a green/orange/red bolt with the rate (decision 62). */
    fb_cpu_speed(&st);

    /* 2c. USB Host gamepad, keyboard, and mouse status icons. */
    {
        q2e_usb_host_status_t hs = {0};
        q2e_usb_host_get_status(&hs);
        const bool flt = usb_host_fault_get();
        fb_glyph(FB_GP_X,    FB_ICON_Y, s_gamepad_icon,  10, flt ? FB_RED : (hs.gamepads  > 0 ? FB_GREEN : FB_DARK_GREY));
        fb_glyph(FB_KBD_X,   FB_ICON_Y, s_keyboard_icon, 10, flt ? FB_RED : (hs.keyboards > 0 ? FB_GREEN : FB_DARK_GREY));
        fb_glyph(FB_MOUSE_X, FB_ICON_Y, s_mouse_icon,    10, flt ? FB_RED : (hs.mice      > 0 ? FB_GREEN : FB_DARK_GREY));
    }

    /* 2d. Hardware debugger indicator (shown when FPGA + firmware both have debugger). */
    if (dbg_on) {
        fb_glyph(FB_DBG_X, FB_ICON_Y, s_dbg_icon, 10, FB_VIOLET);
        ESP_LOGI(TAG, "Splash: debugger indicator ON");
    }

    /* 3. Status notes initial text (no NET: prefix) */
    s_splash_disk[0] = '\0';
    snprintf(s_splash_net, sizeof s_splash_net, "CONNECTING...");
    s_splash_time[0] = '\0';
    fb_text(FB_LABEL_X, FB_NOTE_Y, s_splash_net, FB_FRAME);

    /* 4. Slot Lines 1..7 (Slot 3 reports live RamWorks III size from board_cfg_ram()) */
    for (int s = 1; s <= 7; s++) {
        const int y = FB_SLOT_Y0 + (s - 1) * FB_SLOT_DY;
        const bool pop = q2e_slot_info[s].populated;
        fb_dot(FB_LABEL_X + 6, y + 8, 3, pop ? FB_GREEN : FB_DARK_GREY);
        char line[48];
        if (s == 3 && pop && strncmp(q2e_slot_info[s].card_name, "RAMWORKS", 8) == 0) {
            snprintf(line, sizeof line, "S3: RAMWORKS III %s", board_cfg_ram_name(board_cfg_ram()));
        } else {
            snprintf(line, sizeof line, "%s: %s", q2e_slot_info[s].slot_str, q2e_slot_info[s].card_name);
        }
        fb_text(FB_LABEL_X + 20, y, line, pop ? FB_WHITE : FB_FRAME);
    }

    /* 5. Clock Line (Row 8, Y = 404) */
    {
        const int y = FB_SLOT_Y0 + 7 * FB_SLOT_DY;
#ifdef Q2E_CLOCK_LABEL   /* Tools/apply_profile.py: the profile's clock */
        const char *clk_name = "CK: " Q2E_CLOCK_LABEL;
        const bool clk_active = true;
#else
        const char *clk_name = "CK: (NO CLOCK)";
        const bool clk_active = false;
#endif
        fb_dot(FB_LABEL_X + 6, y + 8, 3, clk_active ? FB_GREEN : FB_DARK_GREY);
        fb_text(FB_LABEL_X + 20, y, clk_name, clk_active ? FB_WHITE : FB_FRAME);
    }

    /* 5b. Live Runtime Summary Line (Y = 424, between Clock row and Footer) */
    {
        const uint8_t spd = st.spd_present ? (a2_speed_wanted() & Q2E_SPD_MASK) : 0;
        static const char *const spd_short[3] = { "1.023M", "3.58M", "7.16M" };
        const uint8_t vcfg = board_cfg_vcfg();
        const int scanl = q2e_scanl_percent(Q2E_VCFG_SCANL(vcfg));
        char vlabel[24];
        if (Q2E_VCFG_VMODE(vcfg) == 0 && scanl == 0) {
            snprintf(vlabel, sizeof vlabel, "RAW");
        } else if (scanl > 0) {
            snprintf(vlabel, sizeof vlabel, "%s %d%%", q2e_vmode_name(Q2E_VCFG_VMODE(vcfg)), scanl);
        } else {
            snprintf(vlabel, sizeof vlabel, "%s", q2e_vmode_name(Q2E_VCFG_VMODE(vcfg)));
        }
        for (char *p = vlabel; *p; p++) {
            if (*p == '_') *p = ' ';
            else *p = (char)toupper((unsigned char)*p);
        }
        char romset[20];
        snprintf(romset, sizeof romset, "%s", a2_rom_active_set());
        for (char *p = romset; *p; p++) *p = (char)toupper((unsigned char)*p);
        char summary[64];
        snprintf(summary, sizeof summary, "%s  %s  %s", spd_short[spd > 2 ? 0 : spd], vlabel, romset);
        if (strlen(summary) > 44) summary[44] = '\0';
        fb_text(FB_LABEL_X, 424, summary, FB_BLUE);
        ESP_LOGI(TAG, "Splash runtime: %s", summary);
    }

    /* 6. Initial QR code placeholder: empty QR code before Wi-Fi connects */
    {
        char code[16] = "";
        if (board_cfg_auth_on()) {
            snprintf(code, sizeof code, "CODE %s", board_cfg_token());
        }
        const char *lines[3] = { "CONNECTING...", code[0] ? code : NULL, NULL };
        fb_qr_box(NULL, lines);
    }

    fb_send_palette();
    fb_send_lines(0, FB_H);
    const uint8_t on[] = { Q2E_CMD_FB_CTRL, 1 };
    splash_send(on, sizeof on);
    fb_unlock();
    ESP_LOGI(TAG, "Splash: 720 x 480 framebuffer, sent in %d ms", (int)((esp_timer_get_time() - t0) / 1000));
    return true;
}

static void fb_send_palette(void)
{
    const int np = sizeof splash_fb_pal / 3;
    for (int i = 0; i < np; i += 20) {
        const int n = np - i < 20 ? np - i : 20;
        uint8_t pkt[3 + 60] = { Q2E_CMD_FB_PAL, i, n };
        memcpy(&pkt[3], splash_fb_pal[i], 3 * n);
        splash_send(pkt, 3 + 3 * n);
    }
}

/* Its own screen, so the boot splash stays as designed: which ROMs failed, and what
 * to do.  Needs the framebuffer; without one the USB log is all there is.  The FPGA
 * keeps showing it after the buffer here is freed, so nothing else draws over it. */
static void rom_error_screen(void)
{
    a2_status_t st = { 0 };
    for (int i = 0; i < 40; i++) {
        a2_get_status(&st);
        if (st.tel_valid && st.ddr_ready) break;
        vTaskDelay(pdMS_TO_TICKS(50));
    }
    if (!st.tel_valid || !st.ddr_ready || !st.fb_present) return;
    fb_lock();
    uint8_t *prev = s_fb;
    s_fb = heap_caps_malloc(FB_W * FB_H, MALLOC_CAP_SPIRAM);
    if (!s_fb) { s_fb = prev; fb_unlock(); return; }
    memset(s_fb, FB_BLACK, FB_W * FB_H);

    const bool fatal = a2_rom_fatal();
    int y = 96;
    fb_text(FB_LABEL_X, y, "ROM ERROR", FB_RED);
    y += 48;
    for (int i = 0; i < a2_rom_fail_count(); i++, y += 24) fb_text(FB_LABEL_X, y, a2_rom_fail_line(i), FB_WHITE);
    y += 24;
    fb_text(FB_LABEL_X, y, fatal ? "THE //E CANNOT START." : "STARTING WITHOUT THEM...", fatal ? FB_RED : FB_YELLOW);
    y += 48;
    fb_text(FB_LABEL_X, y, "PUT THE ROM FILES BESIDE THE BUNDLE", FB_FRAME);
    fb_text(FB_LABEL_X, y + 24, "AND FLASH IT AGAIN.", FB_FRAME);
    fb_footer(splash_dbg_active(&st));

    fb_send_palette();
    fb_send_lines(0, FB_H);
    const uint8_t on[] = { Q2E_CMD_FB_CTRL, 1 };
    splash_send(on, sizeof on);
    heap_caps_free(s_fb);
    s_fb = prev;
    fb_unlock();
    if (!fatal) vTaskDelay(pdMS_TO_TICKS(6000));   /* long enough to read, then the normal boot */
}

void a2_disk_update_screen(const char *target_profile)
{
    a2_status_t st = { 0 };
    for (int i = 0; i < 40; i++) {
        a2_get_status(&st);
        if (st.tel_valid && st.ddr_ready) break;
        vTaskDelay(pdMS_TO_TICKS(50));
    }
    if (!st.tel_valid || !st.ddr_ready || !st.fb_present) return;
    fb_lock();
    uint8_t *prev = s_fb;
    s_fb = heap_caps_malloc(FB_W * FB_H, MALLOC_CAP_SPIRAM);
    if (!s_fb) { s_fb = prev; fb_unlock(); return; }
    memset(s_fb, FB_BLACK, FB_W * FB_H);

    char cur[24], tgt[24], prof_line[64];
    snprintf(cur, sizeof cur, "%s", Q2E_PROFILE_NAME);
    for (char *p = cur; *p; p++) *p = toupper((unsigned char)*p);
    tgt[0] = '\0';
    if (target_profile && target_profile[0]) {
        snprintf(tgt, sizeof tgt, "%s", target_profile);
        for (char *p = tgt; *p; p++) *p = toupper((unsigned char)*p);
    }
    if (tgt[0] && strcmp(cur, tgt) != 0) {
        snprintf(prof_line, sizeof prof_line, "PROFILE: %s -> %s", cur, tgt);
    } else {
        snprintf(prof_line, sizeof prof_line, "PROFILE: %s", tgt[0] ? tgt : cur);
    }

    int y = 132;
    fb_text(FB_LABEL_X, y, "FIRMWARE UPDATE", FB_YELLOW);
    y += 40;
    fb_text(FB_LABEL_X, y, prof_line, FB_YELLOW);
    y += 44;
    fb_text(FB_LABEL_X, y, "UPDATING... DO NOT TURN OFF.", FB_WHITE);
    y += 36;
    fb_text(FB_LABEL_X, y, "THE BOARD WILL REBOOT AUTOMATICALLY.", FB_FRAME);
    fb_footer(splash_dbg_active(&st));

    fb_send_palette();
    fb_send_lines(0, FB_H);
    const uint8_t on[] = { Q2E_CMD_FB_CTRL, 1 };
    splash_send(on, sizeof on);
    heap_caps_free(s_fb);
    s_fb = prev;
    fb_unlock();
}

/* Shown for 5 seconds on the first boot after flashing a profile bundle (even if
 * the normal boot splash is off) so the user looking at HDMI sees immediate
 * confirmation that flashing completed and settings were reset to profile defaults. */
static void flash_complete_screen(void)
{
    a2_status_t st = { 0 };
    for (int i = 0; i < 40; i++) {
        a2_get_status(&st);
        if (st.tel_valid && st.ddr_ready) break;
        vTaskDelay(pdMS_TO_TICKS(50));
    }
    if (!st.tel_valid || !st.ddr_ready || !st.fb_present) return;
    fb_lock();
    uint8_t *prev = s_fb;
    s_fb = heap_caps_malloc(FB_W * FB_H, MALLOC_CAP_SPIRAM);
    if (!s_fb) { s_fb = prev; fb_unlock(); return; }
    memset(s_fb, FB_BLACK, FB_W * FB_H);

    const bool dbg_on = splash_dbg_active(&st);
    char prof[32], pline[96], rline[64];
    snprintf(prof, sizeof prof, "%s", Q2E_PROFILE_NAME);
    for (char *p = prof; *p; p++) *p = (char)toupper((unsigned char)*p);
#if defined(Q2E_PROFILE_CUSTOM) && Q2E_PROFILE_CUSTOM && defined(Q2E_PROFILE_BASE)
    if (Q2E_PROFILE_BASE[0]) {
        char base[24];
        snprintf(base, sizeof base, "%s", Q2E_PROFILE_BASE);
        for (char *p = base; *p; p++) *p = (char)toupper((unsigned char)*p);
        snprintf(pline, sizeof pline, "PROFILE: %s (BASE: %s)", prof, base);
    } else {
        snprintf(pline, sizeof pline, "PROFILE: %s (CUSTOM)", prof);
    }
#else
    snprintf(pline, sizeof pline, "PROFILE: %s", prof);
#endif
    if (strlen(pline) > 44) pline[44] = '\0';

    char rset[20];
    snprintf(rset, sizeof rset, "%s", a2_rom_active_set());
    for (char *p = rset; *p; p++) *p = (char)toupper((unsigned char)*p);
    snprintf(rline, sizeof rline, "ROM SET: %s%s", rset, dbg_on ? "   DEBUGGER: ON" : "");

    int y = 124;
    fb_text(FB_LABEL_X, y, "FLASHING COMPLETE", FB_GREEN);
    y += 44;
    fb_text(FB_LABEL_X, y, pline, FB_WHITE);
    y += 32;
    fb_text(FB_LABEL_X, y, rline, dbg_on ? FB_VIOLET : FB_BLUE);
    y += 40;
    fb_text(FB_LABEL_X, y, "SETTINGS & DRIVES RESET TO", FB_FRAME);
    y += 24;
    fb_text(FB_LABEL_X, y, "PROFILE DEFAULTS. BOOTING...", FB_FRAME);
    fb_footer(dbg_on);

    fb_send_palette();
    fb_send_lines(0, FB_H);
    const uint8_t on[] = { Q2E_CMD_FB_CTRL, 1 };
    splash_send(on, sizeof on);
    heap_caps_free(s_fb);
    s_fb = prev;
    fb_unlock();
    ESP_LOGI(TAG, "HDMI notice: FLASHING COMPLETE (profile=%s, holding 5s)", Q2E_PROFILE_NAME);
    vTaskDelay(pdMS_TO_TICKS(5000));
}

static void splash_row(int row, const char *text)
{
    if (s_fb) return;
    uint8_t line[40];   /* $Ax is normal, uppercase */
    for (int i = 0, end = 0; i < 40; i++) {
        if (!text[i]) end = 1;
        line[i] = (end ? ' ' : toupper((unsigned char)text[i])) | 0x80;
    }
    splash_write(a2_text_base(false) + a2_text_row_offset(row), line);
}

static void splash_scanline(int y, const uint8_t *bytes)
{
    splash_write(a2_hgr_base(false) + a2_hgr_line_offset(y), bytes);
}

static void gr_bar(int y, int percent, const uint8_t colour[2])
{
    if (!s_splash_on || s_fb) return;   /* the framebuffer splash draws no bars */
    for (int r = 0; r < BAR_H; r++) {
        uint8_t line[40];
        memcpy(line, art_row(y + r), 40);
        for (int i = 0; i < BAR_COLS; i++) {
            int col = BAR_COL + i;
            line[col] = (r == 0 || r == BAR_H - 1) ? 0x7F
                      : (i * 100 < percent * BAR_COLS) ? colour[col & 1] : 0;
        }
        splash_scanline(y + r, line);
    }
}

/* Neither Wi-Fi nor NTP reports a percentage, so these two bars fill by time and
 * stop short of full until the result arrives. One task owns both, so a late
 * progress draw cannot overwrite the result. 0 waiting, 1 good, 2 failed. */
enum { WIFI_FILL_MS = 7000, NTP_FILL_MS = 500 };    /* typical join; NTP takes 0.2 s, too quick to see */
static volatile int s_wifi_state, s_ntp_state;
static SemaphoreHandle_t s_bars_done;

static void bar_fill(int y, volatile int *state, int fill_ms, int min_ms)
{
    TickType_t t0 = xTaskGetTickCount();
    int last = -1;
    int ms = 0;
    while (!*state || ms < min_ms) {
        ms = pdTICKS_TO_MS(xTaskGetTickCount() - t0);
        int pct = ms * 100 / fill_ms;
        if (pct > 95) pct = 95;
        if (pct * BAR_COLS / 100 != last) {
            last = pct * BAR_COLS / 100;
            gr_bar(y, pct, BAR_BLUE);
        }
        vTaskDelay(pdMS_TO_TICKS(50));
    }
    gr_bar(y, 100, *state == 1 ? BAR_GREEN : BAR_ORANGE);
}

static void splash_bars_task(void *arg)
{
    if (!s_fb) {
        bar_fill(WIFI_Y, &s_wifi_state, WIFI_FILL_MS, 0);
        bar_fill(NTP_Y, &s_ntp_state, NTP_FILL_MS, NTP_FILL_MS);
    }
    xSemaphoreGive(s_bars_done);
    vTaskDelete(NULL);
}

static void splash_start(void)
{
    if (!fb_start()) {
        for (int y = 0; y < SPLASH_H; y++) splash_scanline(y, art_row(y));
        for (int row = 20; row < 24; row++) splash_row(row, "");
        const uint8_t on[] = { Q2E_CMD_SPLASH_MODE, 1 };
        a2_send_raw_packet(on, sizeof(on));
        gr_bar(DISK_Y, 0, BAR_GREEN);
        gr_bar(NTP_Y, 0, BAR_BLUE);
    }
    s_bars_done = xSemaphoreCreateBinary();
    if (!s_bars_done) return;
    if (xTaskCreate(splash_bars_task, "splash_bars", 4096, NULL, 3, NULL) != pdPASS) {
        vSemaphoreDelete(s_bars_done);      /* a2_disk_splash_ntp would wait on it forever */
        s_bars_done = NULL;
    }
}

static void splash_drive(int slot, int drive, const char *path, const char *status)
{
    if (!s_splash_on) return;
    const char *name = strrchr(path, '/');
    name = name ? name + 1 : path;
    char clean_name[32] = { 0 };
    if (name && name[0]) {
        snprintf(clean_name, sizeof clean_name, "%s", name);
        char *dot = strrchr(clean_name, '.');
        if (dot) *dot = '\0';
        for (char *p = clean_name; *p; p++) *p = toupper((unsigned char)*p);
    }
    fb_lock();
    if (s_fb) {
        if (slot >= 1 && slot <= 7) {
            /* Only drive 1 (or drive 2 if drive 1 was unmounted) populates the slot text */
            if (drive == 1 || !s_status.mounted[a2_disk_index(slot, 1)]) {
                const int y = FB_SLOT_Y0 + (slot - 1) * FB_SLOT_DY;
                char line[96];
                if (q2e_slot_info[slot].populated && clean_name[0]) {
                    snprintf(line, sizeof line, "%s: %s (%s)", q2e_slot_info[slot].slot_str,
                             q2e_slot_info[slot].card_name, clean_name);
                } else {
                    snprintf(line, sizeof line, "%s: %s", q2e_slot_info[slot].slot_str,
                             q2e_slot_info[slot].card_name);
                }
                if (strlen(line) > FB_NOTE_CHARS) line[FB_NOTE_CHARS] = '\0';
                const uint8_t col = (strcmp(status, "FAILED") == 0) ? FB_RED
                                  : (q2e_slot_info[slot].populated ? FB_GREEN : FB_DARK_GREY);
                fb_rect(FB_LABEL_X, y, FB_CLEAR_X - 10 - FB_LABEL_X, 16, FB_BLACK);
                fb_dot(FB_LABEL_X + 6, y + 8, 3, col);
                fb_text(FB_LABEL_X + 20, y, line, q2e_slot_info[slot].populated ? FB_WHITE : FB_FRAME);
                fb_send_lines(y, y + 16);
            }
        }
        fb_unlock();
        return;
    }
    fb_unlock();
    char line[64];
    snprintf(line, sizeof(line), "S%dD%d  %-24.24s %7s", slot, drive,
             clean_name[0] ? clean_name : "(empty)", status);
    splash_row(20 + (slot - 6) * 2 + drive - 1, line);
}

static volatile bool s_mounting;      /* WOZ upload in progress: avoid 5 ms SPI queue waits */

static esp_err_t a2_disk_upload_woz(int drive, const char *path, size_t file_len, bool force_ro, bool eject_first)
{
    bool write_protected = force_ro;
    FILE *f = force_ro ? fopen(path, "rb") : fopen(path, "r+b");
    if (!f && !force_ro && (errno == EACCES || errno == EROFS)) {
        ESP_LOGW(TAG, "%s is read-only on the card: write protected", path);
        write_protected = true;
        f = fopen(path, "rb");
    }
    if (!f) {
        ESP_LOGE(TAG, "Cannot open WOZ file: %s", path);
        return ESP_ERR_NOT_FOUND;
    }

    if (file_len < 256 || file_len > WOZ_MAX_BYTES) {
        fclose(f);
        ESP_LOGE(TAG, "%s: %u bytes is no WOZ image; slot 6 takes 256 B to 1 MB",
                 path, (unsigned)file_len);
        return ESP_ERR_INVALID_SIZE;
    }

    ESP_LOGI(TAG, "Uploading WOZ to Drive %d from %s (%u bytes)...", drive + 1, path, (unsigned)file_len);

    // Read header (check WOZ format)
    uint8_t header[24];
    if (fread(header, 1, 24, f) != 24) {
        fclose(f);
        return ESP_ERR_INVALID_SIZE;
    }
    if (memcmp(header, "WOZ1", 4) != 0 && memcmp(header, "WOZ2", 4) != 0) {
        ESP_LOGE(TAG, "%s: header is not WOZ1 or WOZ2 ('%.4s'); slot 6 plays WOZ only",
                 path, (char *)header);
        fclose(f);
        return ESP_ERR_INVALID_STATE;
    }
    if (header[22] != 0) write_protected = true;

    /* Valid WOZ header: now eject any old disk before streaming so the //e never reads/writes a half-loaded image. */
    if (eject_first) {
        a2_disk_eject_woz(drive);
    }

    // Rewind and stream in 56-byte chunks (28 even words; 7-byte header + 56 = 63 <= 64 B frame)
    setvbuf(f, NULL, _IOFBF, 4096);
    fseek(f, 0, SEEK_SET);

    const size_t CHUNK = 56;
    uint8_t chunk_buf[CHUNK];
    size_t offset = 0;
    a2_spi_woz_tx_reset();
    s_mounting = true;

    while (offset < file_len) {
        size_t r = fread(chunk_buf, 1, CHUNK, f);
        if (r == 0) {
            s_mounting = false;
            ESP_LOGE(TAG, "WOZ upload premature EOF at %u / %u bytes",
                     (unsigned)offset, (unsigned)file_len);
            fclose(f);
            a2_disk_eject_woz(drive);
            return ESP_FAIL;
        }

        // If chunk covers CRC32 at offset 4..7, zero it out per WOZ spec
        if (offset < 8 && offset + r >= 8) {
            for (size_t i = 0; i < r; i++) {
                if (offset + i >= 4 && offset + i <= 7) chunk_buf[i] = 0;
            }
        }

        bool is_last = (offset + r >= file_len);
        uint8_t flags = 0;
        if (is_last) {
            flags |= Q2E_DSK_UP_FLAG_LAST;
            if (write_protected) flags |= Q2E_DSK_UP_FLAG_RO;
        }

        uint8_t pkt[7 + CHUNK];
        pkt[0] = Q2E_CMD_WOZ_CHUNK; // floppy chunk
        pkt[1] = (uint8_t)(drive & 1);
        pkt[2] = (uint8_t)(offset & 0xFF);
        pkt[3] = (uint8_t)((offset >> 8) & 0xFF);
        pkt[4] = (uint8_t)((offset >> 16) & 0x0F);
        pkt[5] = (uint8_t)r;
        pkt[6] = flags;
        memcpy(&pkt[7], chunk_buf, r);

        esp_err_t ret = a2_send_raw_packet(pkt, 7 + r);
        if (ret != ESP_OK) {
            s_mounting = false;
            ESP_LOGE(TAG, "SPI send failed at offset %u", (unsigned)offset);
            fclose(f);
            a2_disk_eject_woz(drive);
            return ret;
        }

        offset += r;
        if ((offset % 32768) < CHUNK || is_last) {
            ESP_LOGI(TAG, "WOZ upload: %u / %u bytes (%.1f%%)",
                     (unsigned)offset, (unsigned)file_len, (double)offset * 100.0 / file_len);
        }
        if (s_splash && ((offset % 8192) < CHUNK || is_last)) {
            char pct[12];
            snprintf(pct, sizeof(pct), "%u%%", (unsigned)((uint64_t)offset * 100 / file_len));
            splash_drive(Q2E_SLOT_DISK2, drive + 1, path, pct);
            gr_bar(DISK_Y, (int)((uint64_t)offset * 100 / file_len), BAR_GREEN);
        }
    }

    a2_spi_drain_queue(2000);
    s_mounting = false;
    fclose(f);
    const uint32_t tx_fails = a2_spi_woz_tx_failures();
    if (tx_fails > 0) {
        ESP_LOGE(TAG, "WOZ upload failed: %u SPI chunk(s) lost on Drive %d", (unsigned)tx_fails, drive + 1);
        a2_disk_eject_woz(drive);
        return ESP_FAIL;
    }
    ESP_LOGI(TAG, "WOZ upload complete! Drive %d ready.", drive + 1);
    return ESP_OK;
}

static bool save_floppy_now(int drive);
static portMUX_TYPE s_fl_mux = portMUX_INITIALIZER_UNLOCKED;
static volatile uint8_t s_fl_hold_mask;     /* bit per drive: DDR3 is not the disk s_status names */
static volatile uint8_t s_fl_hold_ack_mask; /* bit per drive: SPI task saw hold and drive is idle */
static volatile uint8_t s_fl_active_mask;   /* bit per drive: SPI task is actively walking this drive */
static volatile uint8_t s_fl_failed;        /* bit per drive: its last save failed */
static uint32_t s_hd_offset[2];         /* byte offset into Slot 7 image (0 raw, >=64 .2mg) */
static uint32_t s_hd_blocks[2];         /* valid 512-byte block count (guarded by s_hd_mux) */

static bool same_path(const char *a, const char *b);

static void wait_hd_wb_idle(int drive)
{
    const uint8_t bit = (uint8_t)(1u << (drive & 1));
    vTaskDelay(pdMS_TO_TICKS(20));
    for (int ms = 0; (s_hd_wb_active_mask & bit) && ms < 2000; ms += 10) {
        vTaskDelay(pdMS_TO_TICKS(10));
    }
}

esp_err_t a2_disk_mount(int slot, int drive, const char *path)
{
    return a2_disk_mount_ro(slot, drive, path, false);
}

esp_err_t a2_disk_mount_ro(int slot, int drive, const char *path, bool ro)
{
    const bool is_disk2 = (Q2E_SLOT_DISK2 != 0 && slot == Q2E_SLOT_DISK2);
    const bool is_hd    = (Q2E_SLOT_PRODOS_HD != 0 && slot == Q2E_SLOT_PRODOS_HD);
    if (!is_disk2 && !is_hd) return ESP_ERR_INVALID_ARG;
    if (drive != 1 && drive != 2) return ESP_ERR_INVALID_ARG;
    if (!path || !path[0]) return ESP_ERR_INVALID_ARG;

    if (!q2e_slot_info[slot].populated) {
        ESP_LOGW(TAG, "Cannot mount to Slot %d: slot has no card installed", slot);
        return ESP_ERR_NOT_SUPPORTED;
    }

    struct stat st;
    if (stat(path, &st) != 0) {
        ESP_LOGE(TAG, "File not found: %s", path);
        return ESP_ERR_NOT_FOUND;
    }

    disk_mux_ensure();
    if (!s_disk_mux || xSemaphoreTake(s_disk_mux, portMAX_DELAY) != pdTRUE) return ESP_ERR_TIMEOUT;

    /* Prevent mounting the same image in two drives simultaneously (concurrent writes would corrupt it). */
    const int target_idx = a2_disk_index(slot, drive);
    for (int j = 0; j < 4; j++) {
        if (j != target_idx && s_status.mounted[j] && same_path(s_status.path[j], path)) {
            ESP_LOGW(TAG, "Refusing dual mount of %s (already mounted in %s)", path, k_drive_key[j]);
            xSemaphoreGive(s_disk_mux);
            return ESP_ERR_NOT_ALLOWED;
        }
    }

    if (is_disk2) {
        const int d = drive - 1;
        const uint8_t dbit = (uint8_t)(1u << d);
        if (!save_floppy_now(d)) {            /* before the old disk leaves DDR3 */
            xSemaphoreGive(s_disk_mux);
            return ESP_ERR_NOT_FINISHED;
        }
        const bool was_mounted = s_status.mounted[target_idx];
        esp_err_t err = a2_disk_upload_woz(d, path, (size_t)st.st_size, ro, was_mounted);
        if (err == ESP_OK) {
            const int i = a2_disk_index(slot, drive);
            strncpy(s_status.path[i], path, sizeof(s_status.path[i]) - 1);
            s_status.path[i][sizeof(s_status.path[i]) - 1] = '\0';
            s_status.mounted[i] = true;
            s_status.bytes[d] = (uint32_t)st.st_size;
            s_status.mount_failed &= (uint8_t)~(1u << i);
            a2_disk_send_control();
            a2_disk_save_config();
        }
        /* A rejected image never touched DDR3 (nor ejected the old disk).  One that failed
         * part way already ejected the FPGA drive, so clear s_status to stay in sync. */
        const bool hold_this = (err != ESP_OK && err != ESP_ERR_NOT_FOUND &&
                                err != ESP_ERR_INVALID_SIZE && err != ESP_ERR_INVALID_STATE);
        if (hold_this && was_mounted) {
            s_status.mounted[target_idx] = false;
            s_status.path[target_idx][0] = '\0';
            s_status.bytes[d] = 0;
            a2_disk_send_control();
            a2_disk_save_config();
        }
        portENTER_CRITICAL(&s_fl_mux);
        if (hold_this) {
            s_fl_hold_mask |= dbit;
        } else {
            s_fl_hold_mask &= (uint8_t)~dbit;
            s_fl_hold_ack_mask &= (uint8_t)~dbit;
        }
        portEXIT_CRITICAL(&s_fl_mux);
        if (hold_this) {
            ESP_LOGE(TAG, "Slot 6 D%d load failed part way: no floppy saves on D%d until the next mount", drive, drive);
        }
        xSemaphoreGive(s_disk_mux);
        if (err == ESP_OK) {
            ESP_LOGI(TAG, LOG_DRIVES_CHANGED);
        }
        return err;
    } else { // Slot 7 ProDOS HD: whole 512-byte blocks, 1..65,535 (raw or .2mg)
        uint32_t data_off = 0;
        uint64_t data_len = (uint64_t)st.st_size;
        bool ro_2mg = false;
        FILE *hf = fopen(path, "rb");
        if (hf && st.st_size >= 64) {
            uint8_t hdr[64];
            if (fread(hdr, 1, sizeof hdr, hf) == sizeof hdr && memcmp(hdr, "2IMG", 4) == 0) {
                uint32_t fmt = (uint32_t)hdr[0x0C] | ((uint32_t)hdr[0x0D] << 8) |
                               ((uint32_t)hdr[0x0E] << 16) | ((uint32_t)hdr[0x0F] << 24);
                if (fmt != 1) {
                    fclose(hf);
                    ESP_LOGE(TAG, "%s: 2IMG format %u is not ProDOS order", path, (unsigned)fmt);
                    xSemaphoreGive(s_disk_mux);
                    return ESP_ERR_INVALID_STATE;
                }
                /* 2IMG flags bit 31 (byte 0x13 bit 7): volume locked / write-protected */
                if ((hdr[0x13] & 0x80u) != 0) ro_2mg = true;
                uint32_t off = (uint32_t)hdr[0x18] | ((uint32_t)hdr[0x19] << 8) |
                               ((uint32_t)hdr[0x1A] << 16) | ((uint32_t)hdr[0x1B] << 24);
                uint32_t len = (uint32_t)hdr[0x1C] | ((uint32_t)hdr[0x1D] << 8) |
                               ((uint32_t)hdr[0x1E] << 16) | ((uint32_t)hdr[0x1F] << 24);
                if (off == 0) off = 64;
                if (off >= 64 && (uint64_t)off <= (uint64_t)st.st_size) {
                    data_off = off;
                    data_len = len ? (uint64_t)len : ((uint64_t)st.st_size - off);
                    if ((uint64_t)off + data_len > (uint64_t)st.st_size) data_len = 0;
                } else {
                    data_len = 0;
                }
            }
        }
        if (hf) fclose(hf);
        if (data_len < A2_BLOCK_BYTES || data_len % A2_BLOCK_BYTES != 0 ||
            data_len > (uint64_t)HD_MAX_BLOCKS * A2_BLOCK_BYTES) {
            ESP_LOGE(TAG, "%s: %lld bytes is no ProDOS volume; slot 7 takes whole 512-byte blocks up to 32 MB",
                     path, (long long)st.st_size);
            xSemaphoreGive(s_disk_mux);
            return ESP_ERR_INVALID_SIZE;
        }
        bool ro_effective = ro || ro_2mg;
        if (!ro_effective) {
            FILE *wf = fopen(path, "r+b");
            if (wf) fclose(wf);
            else if (errno == EACCES || errno == EROFS) ro_effective = true;
        }
        uint32_t blocks = (uint32_t)(data_len / A2_BLOCK_BYTES);
        wait_hd_wb_idle(drive - 1);
        if (s_hd_mux) xSemaphoreTake(s_hd_mux, portMAX_DELAY);
        if (s_hd_files[drive - 1]) {
            fsync(fileno(s_hd_files[drive - 1]));
            fclose(s_hd_files[drive - 1]);
            s_hd_files[drive - 1] = NULL;
            s_hd_paths[drive - 1][0] = '\0';
        }
        s_hd_offset[drive - 1] = data_off;
        s_hd_blocks[drive - 1] = blocks;
        s_hd_ro[drive - 1] = ro_effective;
        strncpy(s_hd_target_path[drive - 1], path, sizeof(s_hd_target_path[drive - 1]) - 1);
        s_hd_target_path[drive - 1][sizeof(s_hd_target_path[drive - 1]) - 1] = '\0';
        if (s_hd_mux) xSemaphoreGive(s_hd_mux);
        const int i = a2_disk_index(slot, drive);
        strncpy(s_status.path[i], path, sizeof(s_status.path[i]) - 1);
        s_status.path[i][sizeof(s_status.path[i]) - 1] = '\0';
        s_status.mounted[i] = true;
        s_status.blocks[drive - 1] = blocks;
        s_status.mount_failed &= (uint8_t)~(1u << i);
        ESP_LOGI(TAG, "Mounted HD to Slot 7 Drive %d: %s (%u blocks, %u KB%s)",
                 drive, path, (unsigned)blocks, (unsigned)(blocks / 2),
                 ro_effective ? ", RO" : "");
        a2_disk_send_control();
        a2_disk_save_config();
        xSemaphoreGive(s_disk_mux);
        ESP_LOGI(TAG, LOG_DRIVES_CHANGED);
        return ESP_OK;
    }
}

static void close_hd(int i)
{
    disk_mux_ensure();
    if (s_hd_mux) xSemaphoreTake(s_hd_mux, portMAX_DELAY);
    if (s_hd_files[i]) {
        /* An eject always commits, whatever the write window was: the file is
         * about to be replaced or handed to something else. */
        fsync(fileno(s_hd_files[i]));
        fclose(s_hd_files[i]);
        s_hd_files[i] = NULL;
        s_hd_paths[i][0] = '\0';
    }
    s_hd_target_path[i][0] = '\0';
    s_hd_offset[i] = 0;
    s_hd_blocks[i] = 0;
    s_hd_ro[i] = false;
    if (s_hd_mux) xSemaphoreGive(s_hd_mux);
}

esp_err_t a2_disk_unmount(int slot, int drive)
{
    const bool is_disk2 = (Q2E_SLOT_DISK2 != 0 && slot == Q2E_SLOT_DISK2);
    const bool is_hd    = (Q2E_SLOT_PRODOS_HD != 0 && slot == Q2E_SLOT_PRODOS_HD);
    if (!is_disk2 && !is_hd) return ESP_ERR_INVALID_ARG;
    if (drive != 1 && drive != 2) return ESP_ERR_INVALID_ARG;

    disk_mux_ensure();
    if (!s_disk_mux || xSemaphoreTake(s_disk_mux, portMAX_DELAY) != pdTRUE) return ESP_ERR_TIMEOUT;

    if (is_disk2) {
        const int d = drive - 1;
        if (!save_floppy_now(d)) {
            xSemaphoreGive(s_disk_mux);
            return ESP_ERR_NOT_FINISHED;
        }
        a2_disk_eject_woz(d);
        s_status.bytes[d] = 0;
        portENTER_CRITICAL(&s_fl_mux);
        s_fl_hold_mask &= (uint8_t)~(1u << d);
        s_fl_hold_ack_mask &= (uint8_t)~(1u << d);
        portEXIT_CRITICAL(&s_fl_mux);
    } else {
        wait_hd_wb_idle(drive - 1);
        close_hd(drive - 1);
        s_status.blocks[drive - 1] = 0;
    }
    const int i = a2_disk_index(slot, drive);
    s_status.mounted[i] = false;
    s_status.path[i][0] = '\0';
    s_status.mount_failed &= (uint8_t)~(1u << i);
    a2_disk_send_control();
    a2_disk_save_config();
    xSemaphoreGive(s_disk_mux);
    ESP_LOGI(TAG, LOG_DRIVES_CHANGED);
    return ESP_OK;
}

static esp_err_t mount_first_existing(int slot, int drive, const char *const *candidates, int count)
{
    struct stat st;
    for (int i = 0; i < count; i++) {
        if (stat(candidates[i], &st) == 0) {
            return a2_disk_mount(slot, drive, candidates[i]);
        }
    }
    return a2_disk_mount(slot, drive, candidates[0]);
}

/* ---- Boot presets ------------------------------------------------
 * Each preset ejects the other slot's drives so the //e's autostart scan lands
 * on this one, mounts the first candidate image that exists (the stock
 * filename first, then the ones the images ship under), and cold-resets.
 * The three bodies used to be three copies of the same 18 lines. */
static const char *const k_dos33[] = {
    A2_DISKS_DIR "/DOS33.woz",
    A2_DISKS_DIR "/DOS 3.3 System Master - 680-0210-A.woz",
    A2_DISKS_DIR "/dos33.woz",
};
static const char *const k_prodos[] = {
    A2_DISKS_DIR "/ProDOS_2_4_2.woz",
    A2_DISKS_DIR "/ProDOS.woz",
    A2_DISKS_DIR "/prodos.woz",
};
static const char *const k_totalreplay[] = {
    A2_DISKS_DIR "/TotalReplay.hdv",
    A2_DISKS_DIR "/Total Replay v6.1.hdv",
    A2_DISKS_DIR "/totalreplay.hdv",
};

static const struct {
    const char *name;
    int slot, drive;          /* where the preset mounts */
    int eject_slot;           /* whose two units are ejected first */
    const char *const *candidates;
    int count;
} k_presets[] = {
    { "dos33",       Q2E_SLOT_DISK2,     1, Q2E_SLOT_PRODOS_HD, k_dos33,       (int)(sizeof k_dos33 / sizeof k_dos33[0]) },
    { "prodos",      Q2E_SLOT_DISK2,     1, Q2E_SLOT_PRODOS_HD, k_prodos,      (int)(sizeof k_prodos / sizeof k_prodos[0]) },
    { "totalreplay", Q2E_SLOT_PRODOS_HD, 1, Q2E_SLOT_DISK2,     k_totalreplay, (int)(sizeof k_totalreplay / sizeof k_totalreplay[0]) },
};

esp_err_t a2_disk_boot_preset(const char *preset)
{
    if (!preset) return ESP_ERR_INVALID_ARG;
    ESP_LOGI(TAG, "Boot preset triggered: \"%s\"", preset);

    for (size_t i = 0; i < sizeof k_presets / sizeof k_presets[0]; i++) {
        if (strcasecmp(preset, k_presets[i].name) != 0) continue;
        a2_disk_unmount(k_presets[i].eject_slot, 1);
        a2_disk_unmount(k_presets[i].eject_slot, 2);
        const esp_err_t err = mount_first_existing(k_presets[i].slot, k_presets[i].drive,
                                                   k_presets[i].candidates, k_presets[i].count);
        if (err != ESP_OK) return err;
        vTaskDelay(pdMS_TO_TICKS(100));
        return a2_reset_cold();
    }
    return ESP_ERR_NOT_SUPPORTED;
}

void a2_disk_get_status(a2_disk_status_t *out)
{
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (s_disk_mux && xSemaphoreTake(s_disk_mux, pdMS_TO_TICKS(50)) == pdTRUE) {
        *out = s_status;
        xSemaphoreGive(s_disk_mux);
    }
    out->save_failed = s_fl_failed;
}

static FILE *get_hd_file(int drive)
{
    if (drive < 0 || drive > 1) return NULL;
    const char *path = s_hd_target_path[drive];
    if (!path[0]) {
        if (s_hd_files[drive]) {
            fclose(s_hd_files[drive]);
            s_hd_files[drive] = NULL;
            s_hd_paths[drive][0] = '\0';
        }
        return NULL;
    }
    if (s_hd_files[drive]) {
        if (strcmp(s_hd_paths[drive], path) == 0) {
            return s_hd_files[drive];
        }
        fclose(s_hd_files[drive]);
        s_hd_files[drive] = NULL;
        s_hd_paths[drive][0] = '\0';
    }
    /* A read-only file still reads: its writes come back to the //e as I/O errors. */
    s_hd_files[drive] = s_hd_ro[drive] ? NULL : fopen(path, "r+b");
    if (!s_hd_files[drive]) {
        if (!s_hd_ro[drive]) {
            s_hd_ro[drive] = true;
            portENTER_CRITICAL(&s_ctrl_mux);
            s_ctrl_pkt_snap[3] |= (uint8_t)(4u << drive);
            s_hd_ctrl_dirty = true;
            portEXIT_CRITICAL(&s_ctrl_mux);
        }
        s_hd_files[drive] = fopen(path, "rb");
    }
    if (s_hd_files[drive]) {
        /* Unbuffered: ProDOS accesses random 512 B blocks, so stdio's 1-4 KB
         * read-ahead buffer amplifies every random seek into a multi-sector read. */
        setvbuf(s_hd_files[drive], NULL, _IONBF, 0);
        strncpy(s_hd_paths[drive], path, sizeof(s_hd_paths[drive]) - 1);
    }
    return s_hd_files[drive];
}

static esp_err_t a2_disk_stream_hd_block(int drive, uint16_t blk)
{
    uint8_t blk_buf[A2_BLOCK_BYTES];
    bool err = false;

    xSemaphoreTake(s_hd_mux, portMAX_DELAY);
    FILE *f = get_hd_file(drive);
    if (!f || (uint32_t)blk >= s_hd_blocks[drive] ||
        fseek(f, (long)s_hd_offset[drive] + (long)blk * A2_BLOCK_BYTES, SEEK_SET) != 0 ||
        fread(blk_buf, 1, A2_BLOCK_BYTES, f) != A2_BLOCK_BYTES) {
        ESP_LOGE(TAG, "HD read failed: drive %d, blk %u (blocks=%u, f=%p)",
                 drive, (unsigned)blk, (unsigned)s_hd_blocks[drive], f);
        err = true;
        memset(blk_buf, 0, sizeof(blk_buf));
    }
    xSemaphoreGive(s_hd_mux);

    if (err) {
        uint8_t pkt[Q2E_SPI_FRAME_LEN] = {0};
        pkt[0] = Q2E_CMD_HD_CHUNK;
        pkt[1] = (uint8_t)drive;
        pkt[2] = (uint8_t)(blk & 0xFF);
        pkt[3] = (uint8_t)((blk >> 8) & 0xFF);
        pkt[4] = 0;
        pkt[5] = 0;
        pkt[6] = Q2E_HD_FLAG_LAST | Q2E_HD_FLAG_ERR;
        return a2_spi_send_now(pkt, 8);
    }

    // 10 frames: 9 frames of 28 words (56 bytes data), 1 frame of 4 words (8 bytes data)
    for (int frame = 0; frame < 10; frame++) {
        uint8_t word_off = frame * 28;
        uint8_t word_cnt = (frame == 9) ? 4 : 28;
        bool is_last = (frame == 9);

        uint8_t pkt[Q2E_SPI_FRAME_LEN] = {0};
        pkt[0] = Q2E_CMD_HD_CHUNK;
        pkt[1] = (uint8_t)drive;
        pkt[2] = (uint8_t)(blk & 0xFF);
        pkt[3] = (uint8_t)((blk >> 8) & 0xFF);
        pkt[4] = word_off;
        pkt[5] = word_cnt;
        pkt[6] = is_last ? Q2E_HD_FLAG_LAST : 0x00;
        pkt[7] = 0x00;
        memcpy(&pkt[8], &blk_buf[word_off * 2], word_cnt * 2);

        esp_err_t ret = a2_spi_send_now(pkt, 8 + word_cnt * 2);
        if (ret != ESP_OK) {
            ESP_LOGE(TAG, "SPI send HD frame %d failed: %d", frame, ret);
            return ret;
        }
    }
    return ESP_OK;
}

/* From the SPI task.  The block is on the card, with the FAT updated, before the
 * driver hears it went: write-through, PRD 16 NFR3.
 *
 * Q2E_HD_SYNC_WINDOW_MS = 0 (the default) is exactly that promise.  A value > 0
 * batches the fsync() into that many milliseconds: every block is still written
 * and flushed to the filesystem, but the FAT/metadata commit is deferred, so a
 * power cut inside the window loses the last few blocks the //e was already told
 * had landed.  It buys throughput (the card stops taking a metadata commit per
 * 512-byte sector, which is also what wears it out) at the cost of that window.
 * Build with -DQ2E_HD_SYNC_WINDOW_MS=250 to enable it. */
#ifndef Q2E_HD_SYNC_WINDOW_MS
#define Q2E_HD_SYNC_WINDOW_MS 0
#endif

static esp_err_t save_hd_block(int drive, uint16_t blk)
{
    static uint8_t buf[A2_BLOCK_BYTES];
#if Q2E_HD_SYNC_WINDOW_MS > 0
    static int64_t sync_due_us;      /* only meaningful with the write window on */
#endif
    bool ok = true;
    for (int w = 0; ok && w < 256; w += 16) {
        ok = a2_spi_ddr_read(drive, false, ((uint32_t)blk << 8) | (uint32_t)w,
                             &buf[w * 2]) == ESP_OK;
    }
    if (ok) {
        xSemaphoreTake(s_hd_mux, portMAX_DELAY);
        FILE *f = get_hd_file(drive);
        ok = f && !s_hd_ro[drive] && (uint32_t)blk < s_hd_blocks[drive] &&
             fseek(f, (long)s_hd_offset[drive] + (long)blk * A2_BLOCK_BYTES, SEEK_SET) == 0 &&
             fwrite(buf, 1, A2_BLOCK_BYTES, f) == A2_BLOCK_BYTES && fflush(f) == 0;
#if Q2E_HD_SYNC_WINDOW_MS > 0
        if (ok) {
            const int64_t now = esp_timer_get_time();
            if (now >= sync_due_us) {
                ok = fsync(fileno(f)) == 0;
                sync_due_us = now + (int64_t)Q2E_HD_SYNC_WINDOW_MS * 1000;
            }
        }
#else
        if (ok) ok = fsync(fileno(f)) == 0;
#endif
        xSemaphoreGive(s_hd_mux);
    }
    if (!ok) ESP_LOGE(TAG, "HD write failed: S7D%d blk %u", drive + 1, (unsigned)blk);

    uint8_t pkt[8] = { Q2E_CMD_HD_CHUNK, (uint8_t)drive, (uint8_t)blk, (uint8_t)(blk >> 8), 0, 0,
                       (uint8_t)(Q2E_HD_FLAG_LAST | (ok ? 0 : Q2E_HD_FLAG_ERR)), 0 };
    return a2_spi_send_now(pkt, sizeof pkt);
}

/* ---- saving a floppy ----
 * The file holds the disk and DDR3 holds what the //e has done to it.  When the
 * FPGA provides the per-block dirty map (Q2E_TEL_FL_DIRTY_MAP), only blocks
 * written in DDR3 are read back and written to the card; on older bitstreams or
 * retries, every block is compared against the file.  A write during the walk
 * sets the dirty flag again, and the next walk catches it. */
#define FLOPPY_SETTLE_US 400000       /* PRD 16: on the card within 2 s of the last write */
#define FLOPPY_RETRY_US  2000000      /* after a failed save, on top of the settle */

static struct {
    FILE    *f;
    int      drive;                   /* the one being walked, or -1 */
    uint32_t blk, blocks;
    size_t   bytes;
    bool     wrote;
    bool     rebuild;                 /* write every block, no compare: the file was wrong */
    bool     use_dirty_map;           /* skip clean blocks using FPGA's per-block bitmap */
    uint8_t  dirty_map[256];          /* 2048 bits = 1 MB max WOZ @ 512 B/blk */
    int64_t  t0;                      /* when the walk began */
} s_fl = { .drive = -1 };
static bool s_has_dirty_map = false;
static int64_t       s_fl_since[2];    /* when the drive's flag was first seen; 0 = clean */
static volatile uint8_t s_fl_now_mask;   /* per-drive bit: mount/unmount wants it saved at once */
static volatile bool    s_fl_saving;
static volatile uint8_t s_fl_dirty_mask; /* per-drive bit: dirty or save in progress */

/* The file a path names, as FAT finds it: case folded, "//" and "." dropped, ".."
 * taken back, and the trailing dots and spaces FatFs ignores taken off each name. */
static void norm_path(const char *in, char *out, size_t size)
{
    size_t n = 0;
    while (*in) {
        while (*in == '/') in++;
        const char *seg = in;
        while (*in && *in != '/') in++;
        size_t len = (size_t)(in - seg);
        while (len && (seg[len - 1] == '.' || seg[len - 1] == ' ')) len--;
        if (!len) {
            if (in - seg == 2) while (n && out[--n] != '/') {}   /* ".." */
            continue;                                             /* "", "." */
        }
        if (n + 1 + len >= size) break;
        out[n++] = '/';
        for (size_t i = 0; i < len; i++) out[n++] = (char)tolower((unsigned char)seg[i]);
    }
    out[n] = 0;
}

static bool same_path(const char *a, const char *b)
{
    char x[320], y[320];
    norm_path(a, x, sizeof x);
    norm_path(b, y, sizeof y);
    return strcmp(x, y) == 0;
}

bool a2_disk_path_mounted(const char *path)
{
    a2_disk_status_t d;
    a2_disk_get_status(&d);
    for (int i = 0; i < 4; i++)
        if (d.mounted[i] && same_path(d.path[i], path)) return true;
    return false;
}

void a2_disk_flush_if_mounted(const char *path)
{
    a2_disk_status_t d;
    a2_disk_get_status(&d);
    for (int i = 0; i < 2; i++) {
        if (d.mounted[i] && same_path(d.path[i], path)) {
            if (s_disk_mux && xSemaphoreTake(s_disk_mux, pdMS_TO_TICKS(5000)) == pdTRUE) {
                if (save_floppy_now(i)) {
                    /* Release the hold so the floppy remains active and writable. */
                    portENTER_CRITICAL(&s_fl_mux);
                    s_fl_hold_mask &= (uint8_t)~(1u << i);
                    s_fl_hold_ack_mask &= (uint8_t)~(1u << i);
                    portEXIT_CRITICAL(&s_fl_mux);
                }
                xSemaphoreGive(s_disk_mux);
            }
            return;
        }
    }
}

bool a2_disk_read_file_chunk(const char *path, long offset, size_t want, uint8_t *dst, size_t *out_got)
{
    bool lock_hd = false;
    a2_disk_status_t d;
    a2_disk_get_status(&d);
    for (int i = 2; i < 4; i++) {
        if (d.mounted[i] && same_path(d.path[i], path)) { lock_hd = true; break; }
    }
    if (lock_hd && s_hd_mux) xSemaphoreTake(s_hd_mux, portMAX_DELAY);
    FILE *f = fopen(path, "rb");
    bool ok = false;
    size_t got = 0;
    if (f) {
        if (fseek(f, offset, SEEK_SET) == 0) {
            got = fread(dst, 1, want, f);
            ok = (ferror(f) == 0);
        }
        fclose(f);
    }
    if (lock_hd && s_hd_mux) xSemaphoreGive(s_hd_mux);
    if (out_got) *out_got = got;
    return ok;
}

bool a2_disk_saving(void)
{
    return s_fl_saving;
}

bool a2_disk_mounting(void)
{
    return s_mounting;
}

/* The flag is already clear and DDR3 holds the only copy of the //e's writes, so a
 * save that fails is tried again until it works or the disk is refused its eject. */
static void floppy_failed(int drive)
{
    s_fl_since[drive] = esp_timer_get_time() + FLOPPY_RETRY_US;
    s_fl_failed |= (uint8_t)(1u << drive);
}

static void floppy_end(bool ok)
{
    const int drive = s_fl.drive;
    if (s_fl.f) {
        if (s_fl.wrote) {
            /* The header's CRC no longer matches; WOZ says 0 means there is none. */
            static const uint8_t none[4];
            ok = fseek(s_fl.f, 4, SEEK_SET) == 0 && fwrite(none, 1, 4, s_fl.f) == 4 && ok;
            /* Flush the 4 KB stdio buffer and commit FAT metadata to the card. */
            ok = fflush(s_fl.f) == 0 && fsync(fileno(s_fl.f)) == 0 && ok;
        }
        /* The last sector and the directory only reach the card here. */
        ok = fclose(s_fl.f) == 0 && ok;
        s_fl.f = NULL;
        if (ok && s_fl.wrote)
            ESP_LOGI(TAG, "Saved S6D%d, walk %d ms", drive + 1, (int)((esp_timer_get_time() - s_fl.t0) / 1000));
    }
    s_fl.drive = -1;
    portENTER_CRITICAL(&s_fl_mux);
    if (drive >= 0 && drive < 2) s_fl_active_mask &= (uint8_t)~(1u << drive);
    portEXIT_CRITICAL(&s_fl_mux);
    s_fl_saving = false;
    if (ok) s_fl_failed &= (uint8_t)~(1u << drive);
    else floppy_failed(drive);
}

static bool floppy_next_dirty(void)
{
    if (!s_fl.use_dirty_map) return s_fl.blk < s_fl.blocks;
    while (s_fl.blk < s_fl.blocks) {
        if ((s_fl.dirty_map[s_fl.blk >> 3] >> (s_fl.blk & 7)) & 1u) return true;
        s_fl.blk++;
    }
    return false;
}

static void floppy_begin(int drive)
{
    a2_spi_ddr_clear_dirty(drive);
    s_fl_since[drive] = 0;
    const char *path = s_status.path[a2_disk_index(Q2E_SLOT_DISK2, drive + 1)];
    size_t bytes = s_status.bytes[drive];
    if (!path[0] || !bytes) return;
    s_fl.f = fopen(path, "r+b");
    struct stat st;
    /* DDR3 holds the whole disk, so a file that went away or changed size is written
     * again from it rather than retried for ever.  A read-only file is not touched. */
    s_fl.rebuild = s_fl.f ? fstat(fileno(s_fl.f), &st) != 0 || (size_t)st.st_size != bytes : errno == ENOENT;
    if (s_fl.rebuild) {
        ESP_LOGW(TAG, "S6D%d: %s is missing or not the size it was: writing the whole disk from the drive",
                 drive + 1, path);
        if (s_fl.f) fclose(s_fl.f);
        s_fl.f = fopen(path, "w+b");
    }
    if (!s_fl.f) {
        ESP_LOGE(TAG, "Cannot save S6D%d: %s will not open for writing", drive + 1, path);
        floppy_failed(drive);
        return;
    }
    setvbuf(s_fl.f, NULL, _IOFBF, 4096);
    s_fl.drive = drive;
    portENTER_CRITICAL(&s_fl_mux);
    s_fl_active_mask |= (uint8_t)(1u << drive);
    portEXIT_CRITICAL(&s_fl_mux);
    s_fl.blk = 0;
    s_fl.bytes = bytes;
    s_fl.blocks = (uint32_t)((bytes + A2_BLOCK_BYTES - 1) / A2_BLOCK_BYTES);
    s_fl.wrote = false;
    s_fl.t0 = esp_timer_get_time();
    s_fl_saving = true;

    const bool retry = ((s_fl_failed >> drive) & 1u) != 0;
    s_fl.use_dirty_map = s_has_dirty_map && !s_fl.rebuild && !retry;
    if (s_fl.use_dirty_map) {
        const uint32_t chunks = (s_fl.blocks + 255) / 256;
        for (uint32_t c = 0; c < chunks; c++) {
            if (a2_spi_ddr_read_dirty_map(drive, (uint16_t)(c * 16), &s_fl.dirty_map[c * 32]) != ESP_OK) {
                ESP_LOGE(TAG, "S6D%d: dirty map read failed, save abandoned", drive + 1);
                floppy_end(false);
                return;
            }
        }
        if (!floppy_next_dirty()) {
            floppy_end(true);
            return;
        }
    }
}

static void floppy_step(void)
{
    static uint8_t ddr[A2_BLOCK_BYTES], file[A2_BLOCK_BYTES];
    const size_t at = (size_t)s_fl.blk * A2_BLOCK_BYTES;
    const size_t len = s_fl.bytes - at < A2_BLOCK_BYTES ? s_fl.bytes - at : A2_BLOCK_BYTES;
    /* the file's own first 12 bytes never change, and DDR3's CRC is zeroed */
    const size_t from = s_fl.blk == 0 && !s_fl.rebuild ? 12 : 0;

    for (uint32_t w = 0; w < 256; w += 16) {
        if (a2_spi_ddr_read(s_fl.drive, true, s_fl.blk * 256 + w, &ddr[w * 2]) != ESP_OK) {
            ESP_LOGE(TAG, "S6D%d: DDR3 read failed, save abandoned", s_fl.drive + 1);
            floppy_end(false);
            return;
        }
    }
    if (!s_fl.rebuild && (fseek(s_fl.f, (long)at, SEEK_SET) != 0 || fread(file, 1, len, s_fl.f) != len)) {
        ESP_LOGE(TAG, "S6D%d: file read failed, save abandoned", s_fl.drive + 1);
        floppy_end(false);
        return;
    }
    if (s_fl.rebuild || memcmp(ddr + from, file + from, len - from) != 0) {
        /* Let the 4 KB stdio buffer batch adjacent writes; floppy_end() flushes + fsyncs. */
        if (fseek(s_fl.f, (long)(at + from), SEEK_SET) != 0 ||
            fwrite(ddr + from, 1, len - from, s_fl.f) != len - from) {
            ESP_LOGE(TAG, "S6D%d: file write failed, save abandoned", s_fl.drive + 1);
            floppy_end(false);
            return;
        }
        s_fl.wrote = true;
    }
    s_fl.blk++;
    if (!floppy_next_dirty()) floppy_end(true);
}

static void floppy_service(uint8_t flags)
{
    const bool dirty[2] = { (flags & Q2E_TEL_FLAG_DSK_DIRTY0) != 0,
                            (flags & Q2E_TEL_FLAG_DSK_DIRTY1) != 0 };
    const int64_t now = esp_timer_get_time();

    portENTER_CRITICAL(&s_fl_mux);
    const uint8_t hold = s_fl_hold_mask;
    portEXIT_CRITICAL(&s_fl_mux);

    if (s_fl.drive >= 0 && (hold & (1u << s_fl.drive))) {
        floppy_end(false);
    }

    uint8_t dirty_mask = 0;
    uint8_t ack_mask = 0;
    for (int d = 0; d < 2; d++) {
        const uint8_t bit = (uint8_t)(1u << d);
        if (hold & bit) {
            s_fl_since[d] = 0;
            if (dirty[d]) a2_spi_ddr_clear_dirty(d);
            s_fl_failed &= (uint8_t)~bit;
            if (s_fl.drive != d) ack_mask |= bit;
        } else if (dirty[d] || s_fl_since[d] || s_fl.drive == d) {
            dirty_mask |= bit;
        }
    }

    portENTER_CRITICAL(&s_fl_mux);
    s_fl_dirty_mask = dirty_mask;
    s_fl_now_mask &= (uint8_t)~hold;
    /* Only acknowledge drives that are still held and not actively walking. */
    s_fl_hold_ack_mask = (uint8_t)((s_fl_hold_ack_mask | ack_mask) & s_fl_hold_mask);
    const uint8_t now_mask = s_fl_now_mask;
    portEXIT_CRITICAL(&s_fl_mux);

    if (s_fl.drive >= 0) {
        floppy_step();
        return;
    }
    for (int d = 0; d < 2; d++) {
        const uint8_t bit = (uint8_t)(1u << d);
        if (hold & bit) continue;
        if (dirty[d] && !s_fl_since[d]) s_fl_since[d] = now;
        const bool failed = (s_fl_failed & bit) != 0;   /* a mount can't hurry a retry */
        const bool hurry  = (now_mask & bit) != 0;
        if (s_fl_since[d] && ((hurry && !failed) || now - s_fl_since[d] >= FLOPPY_SETTLE_US)) {
            portENTER_CRITICAL(&s_fl_mux);
            s_fl_now_mask &= (uint8_t)~bit;
            portEXIT_CRITICAL(&s_fl_mux);
            floppy_begin(d);
            return;
        }
    }
    if (now_mask) {
        portENTER_CRITICAL(&s_fl_mux);
        s_fl_now_mask &= (uint8_t)~now_mask;
        portEXIT_CRITICAL(&s_fl_mux);
    }
}

/* Called from outside the SPI task, before a disk leaves DDR3.  False: this floppy
 * could not be saved, so DDR3 is left alone and the caller must not replace it. */
static bool save_floppy_now(int drive)
{
    const uint8_t bit = (uint8_t)(1u << (drive & 1));
    vTaskDelay(pdMS_TO_TICKS(20));        /* a frame's flags, so a write just made counts */

    bool is_dirty;
    portENTER_CRITICAL(&s_fl_mux);
    is_dirty = (s_fl_dirty_mask & bit) != 0;
    if (is_dirty) s_fl_now_mask |= bit;
    portEXIT_CRITICAL(&s_fl_mux);

    if (is_dirty) {
        for (int ms = 0; (s_fl_dirty_mask & bit) && ms < 15000; ms += 20) vTaskDelay(pdMS_TO_TICKS(20));
        if (s_fl_dirty_mask & bit) {
            portENTER_CRITICAL(&s_fl_mux);
            s_fl_now_mask &= (uint8_t)~bit;
            portEXIT_CRITICAL(&s_fl_mux);
            ESP_LOGE(TAG, "S6D%d could not be saved: drive left as it was", (drive & 1) + 1);
            return false;
        }
    }

    portENTER_CRITICAL(&s_fl_mux);
    s_fl_hold_mask |= bit;                /* from here DDR3 stops being the disk s_status names */
    s_fl_hold_ack_mask &= (uint8_t)~bit;
    portEXIT_CRITICAL(&s_fl_mux);

    /* Wait until the SPI task acknowledges the hold and is not walking this drive. */
    for (int ms = 0; ms < 1000; ms += 10) {
        bool idle;
        portENTER_CRITICAL(&s_fl_mux);
        idle = ((s_fl_hold_ack_mask & bit) != 0) && ((s_fl_active_mask & bit) == 0);
        portEXIT_CRITICAL(&s_fl_mux);
        if (idle) return true;
        vTaskDelay(pdMS_TO_TICKS(10));
    }

    bool still_active;
    portENTER_CRITICAL(&s_fl_mux);
    still_active = (s_fl_active_mask & bit) != 0;
    portEXIT_CRITICAL(&s_fl_mux);
    if (still_active) {
        portENTER_CRITICAL(&s_fl_mux);
        s_fl_hold_mask &= (uint8_t)~bit;
        s_fl_hold_ack_mask &= (uint8_t)~bit;
        portEXIT_CRITICAL(&s_fl_mux);
        ESP_LOGE(TAG, "S6D%d still walking after 1000 ms: drive left as it was", (drive & 1) + 1);
        return false;
    }
    return true;
}

static bool     s_hd_servicing = false;
static uint16_t s_hd_serviced_blk = 0xFFFF;
static uint8_t  s_hd_serviced_drv = 0xFF;
static uint8_t  s_hd_stale_frames = 0;

void a2_disk_service_telemetry(uint8_t flags, uint16_t wb_blk, uint8_t head, uint8_t dbg_flags, uint8_t dbg_tidx, bool has_dirty_map)
{
    if (!s_hd_mux || !s_disk_mux) return;
    s_has_dirty_map = has_dirty_map;
    s_status.dbg_flags = dbg_flags;
    s_status.dbg_tidx = dbg_tidx;
    s_status.dsk_head = head;
    bool hd_rb_go  = (flags & Q2E_TEL_FLAG_HD_RB_GO) != 0;
    bool hd_wb_go  = (flags & Q2E_TEL_FLAG_HD_WB_GO) != 0;
    bool hd_wb_drv = (flags & Q2E_TEL_FLAG_HD_RB_DRV) != 0;

    if (hd_wb_go) {
        uint8_t drv = hd_wb_drv ? 1 : 0;
        s_hd_wb_active_mask = (uint8_t)(1u << drv);
        if (s_hd_servicing && s_hd_serviced_blk == wb_blk && s_hd_serviced_drv == drv && ++s_hd_stale_frames >= 5) {
            s_hd_servicing = false;
        }
        if (!s_hd_servicing || s_hd_serviced_blk != wb_blk || s_hd_serviced_drv != drv) {
            s_hd_servicing = true;
            s_hd_serviced_blk = wb_blk;
            s_hd_serviced_drv = drv;
            s_hd_stale_frames = 0;
            /* The FPGA has no timeout, so a lost answer must be sent again.  Saving or
             * reading the same block twice does no harm. */
            if (save_hd_block(drv, wb_blk) != ESP_OK) s_hd_servicing = false;
        }
    } else if (hd_rb_go) {
        s_hd_wb_active_mask = 0;
        uint8_t drv = hd_wb_drv ? 1 : 0;
        if (s_hd_servicing && s_hd_serviced_blk == wb_blk && s_hd_serviced_drv == drv && ++s_hd_stale_frames >= 5) {
            s_hd_servicing = false;
        }
        if (!s_hd_servicing || s_hd_serviced_blk != wb_blk || s_hd_serviced_drv != drv) {
            s_hd_servicing = true;
            s_hd_serviced_blk = wb_blk;
            s_hd_serviced_drv = drv;
            s_hd_stale_frames = 0;
            if (wb_blk == 0 || (wb_blk % 50) == 0) {
                ESP_LOGI(TAG, "HD read S7D%d blk %u", drv + 1, (unsigned)wb_blk);
            }
            if (a2_disk_stream_hd_block(drv, wb_blk) != ESP_OK) s_hd_servicing = false;
        }
    } else {
        s_hd_wb_active_mask = 0;
        s_hd_servicing = false;
        s_hd_stale_frames = 0;
    }

    floppy_service(flags);
}

static const char *const k_profile_drives[4] = {
#ifdef Q2E_PROFILE_DRIVE_S6D1
    Q2E_PROFILE_DRIVE_S6D1,
#else
    "",
#endif
#ifdef Q2E_PROFILE_DRIVE_S6D2
    Q2E_PROFILE_DRIVE_S6D2,
#else
    "",
#endif
#ifdef Q2E_PROFILE_DRIVE_S7D1
    Q2E_PROFILE_DRIVE_S7D1,
#else
    "",
#endif
#ifdef Q2E_PROFILE_DRIVE_S7D2
    Q2E_PROFILE_DRIVE_S7D2,
#else
    "",
#endif
};

/* Resolve a profile drive spec ("", "totalreplay", bare filename, or full /sdcard/... path).
 * Returns true if empty or found on SD; false (with out="") if a non-empty spec is missing. */
static bool resolve_drive_spec(const char *spec, char *out, size_t out_sz)
{
    out[0] = '\0';
    if (!spec || !spec[0]) return true;
    struct stat st;
    if (strcasecmp(spec, "totalreplay") == 0) {
        for (size_t i = 0; i < sizeof k_totalreplay / sizeof k_totalreplay[0]; i++) {
            if (stat(k_totalreplay[i], &st) == 0) {
                snprintf(out, out_sz, "%s", k_totalreplay[i]);
                return true;
            }
        }
        ESP_LOGW(TAG, "Profile drive image not found on SD: totalreplay");
        return false;
    }
    char cand[160];
    if (spec[0] == '/') snprintf(cand, sizeof cand, "%s", spec);
    else snprintf(cand, sizeof cand, A2_DISKS_DIR "/%s", spec);
    if (stat(cand, &st) == 0) {
        snprintf(out, out_sz, "%s", cand);
        return true;
    }
    ESP_LOGW(TAG, "Profile drive image not found on SD: %s", cand);
    return false;
}

esp_err_t a2_disk_apply_drives(const char *const specs[4])
{
    disk_mux_ensure();
    if (!s_disk_mux || !s_hd_mux || !s_cfg_mux) return ESP_ERR_NO_MEM;
    char resolved[4][160] = {{0}};
    bool missing[4] = {false, false, false, false};
    for (int i = 0; i < 4; i++) {
        missing[i] = !resolve_drive_spec(specs ? specs[i] : "", resolved[i], sizeof resolved[i]);
    }
    s_restoring = true;
    for (int i = 0; i < 4; i++) {
        const int slot = i < 2 ? Q2E_SLOT_DISK2 : Q2E_SLOT_PRODOS_HD;
        const int drive = (i & 1) + 1;
        if (!q2e_slot_info[slot].populated) continue;
        if (!resolved[i][0]) {
            if (s_status.mounted[i]) a2_disk_unmount(slot, drive);
            if (missing[i]) s_status.mount_failed |= (uint8_t)(1u << i);
            else s_status.mount_failed &= (uint8_t)~(1u << i);
        } else if (!s_status.mounted[i] || strcmp(s_status.path[i], resolved[i]) != 0) {
            if (a2_disk_mount(slot, drive, resolved[i]) == ESP_OK) {
                s_status.mount_failed &= (uint8_t)~(1u << i);
            } else {
                s_status.mount_failed |= (uint8_t)(1u << i);
            }
        }
    }
    s_restoring = false;
    if (xSemaphoreTake(s_disk_mux, portMAX_DELAY) == pdTRUE) {
        a2_disk_save_config();
        xSemaphoreGive(s_disk_mux);
    }
    ESP_LOGI(TAG, LOG_DRIVES_CHANGED);
    return ESP_OK;
}

esp_err_t a2_disk_reset_drives_to_profile(void)
{
    return a2_disk_apply_drives(k_profile_drives);
}

esp_err_t a2_disk_init(void)
{
    disk_mux_ensure();
    if (!s_disk_mux || !s_hd_mux || !s_cfg_mux) return ESP_ERR_NO_MEM;

    mkdir(A2_DISKS_DIR, 0777);

    char paths[4][160] = {{0}};
    bool seen[4] = {false, false, false, false};
    bool splash_in_cfg = false;
    bool splash_cfg_val = true;
    const bool just_flashed = board_cfg_just_flashed();

    /* A save interrupted between the two renames leaves the old copy as .bak. */
    if (access(CONFIG_PATH, F_OK) != 0 && access(CONFIG_PATH ".bak", F_OK) == 0 &&
        rename(CONFIG_PATH ".bak", CONFIG_PATH) == 0) {
        ESP_LOGW(TAG, "Recovered %s from an interrupted save", CONFIG_PATH);
    }

    // Read config if present (always inspect SPLASH for one-time NVS migration)
    FILE *f = fopen(CONFIG_PATH, "r");
    if (f) {
        char line[256];
        while (fgets(line, sizeof(line), f)) {
            char *p = line;
            while (*p == ' ' || *p == '\t') p++;
            if (*p == '#' || *p == '\r' || *p == '\n' || *p == '\0') continue;
            char *eq = strchr(p, '=');
            if (!eq) continue;
            *eq = '\0';
            char *val = eq + 1;
            while (*val == ' ' || *val == '\t') val++;
            char *eol = val + strlen(val);
            while (eol > val && (*(eol-1) == '\r' || *(eol-1) == '\n' || *(eol-1) == ' ')) {
                *(--eol) = '\0';
            }

            int key;
            for (key = 0; key < 4; key++) {
                if (strcasecmp(p, k_drive_key[key]) == 0) {
                    if (!just_flashed) {
                        strncpy(paths[key], val, sizeof(paths[key]) - 1);
                        seen[key] = true;
                    }
                    break;
                }
            }
            if (key == 4 && strcasecmp(p, "SPLASH") == 0) {
                splash_in_cfg = true;
                splash_cfg_val = (val[0] == '1');
            }
        }
        fclose(f);
        s_status.config_ok = true;
    } else {
        ESP_LOGI(TAG, "%s not found, seeding profile defaults", CONFIG_PATH);
    }

    /* One-time migration of SPLASH= from A2CONFIG.TXT into NVS so SD swaps keep it. */
    if (!board_cfg_splash_stored() && splash_in_cfg) {
        board_cfg_set_splash(splash_cfg_val);
    }
    s_splash_on = board_cfg_splash();

    /* Apply profile starting drives ONLY on first boot after flashing, or for a drive
     * key that has never been written to A2CONFIG.TXT.  An explicit empty S6D1=/S7D1=
     * saved by unmount always persists across normal reboots. */
    bool missing[4] = {false, false, false, false};
    for (int i = 0; i < 4; i++) {
        const int slot = i < 2 ? Q2E_SLOT_DISK2 : Q2E_SLOT_PRODOS_HD;
        if ((just_flashed || !seen[i]) && !paths[i][0] && q2e_slot_info[slot].populated) {
            if (!resolve_drive_spec(k_profile_drives[i], paths[i], sizeof paths[i])) {
                missing[i] = true;
            }
        }
    }

    ESP_LOGI(TAG, "Mounting A2 drives: %s='%s' %s='%s' %s='%s' %s='%s'%s",
             k_drive_key[0], paths[0], k_drive_key[1], paths[1],
             k_drive_key[2], paths[2], k_drive_key[3], paths[3],
             just_flashed ? " (reset to profile defaults after flash)" : "");

    /* The artwork is read from SPIFFS before it is drawn, so a custom splash
     * (uploaded from the Web UI) is what the boot shows. */
    splash_art_load();

    /* Hold the CPU through the FPGA handshake and show the config, then each
     * drive's progress as it mounts.  Not on an original //e: PRD 18.2
     * decision 30.  The release (a2_sys_run, in a2_disk_boot) is a genuine
     * cold start: the FPGA clears the warm-start vector while the CPU is
     * held, so the ROM rescans the slots whatever ran before. */
    const bool sd_ok = sd_test_mounted();
    bool any_failed = !sd_ok;
    if (!sd_ok) {
        ESP_LOGW(TAG, "No microSD card mounted in J_SD1: continuing boot with empty drives");
    }
    a2_sys_hold();
    /* A ROM that is missing or bad gets its own screen first, splash or not.  Fatal:
     * it stays up and the boot does not release the CPU (a2_disk_boot). */
    if (a2_rom_fail_count()) rom_error_screen();
    /* First boot after flashing: show the 5-second green FLASHING COMPLETE notice. */
    if (just_flashed && !a2_rom_fatal()) flash_complete_screen();
    if (s_splash_on && !a2_rom_fatal()) {
        s_splash = true;
        splash_start();
        if (a2_rom_fail_count() > 0) a2_disk_splash_note(0, a2_rom_fail_line(0));
        else if (!sd_ok)             a2_disk_splash_note(0, "NO SD CARD (J_SD1)");
    }
    for (int i = 0; i < 4; i++) {
        const int slot = i < 2 ? Q2E_SLOT_DISK2 : Q2E_SLOT_PRODOS_HD;
        if (q2e_slot_info[slot].populated) {
            if (missing[i]) {
                any_failed = true;
                s_status.mount_failed |= (uint8_t)(1u << i);
                splash_drive(slot, (i & 1) + 1, "MISSING", "FAILED");
            } else {
                splash_drive(slot, (i & 1) + 1, paths[i], "");
            }
        }
    }
    s_restoring = true;
    for (int i = 0; i < 4; i++) {
        if (!paths[i][0]) continue;
        const int slot = i < 2 ? Q2E_SLOT_DISK2 : Q2E_SLOT_PRODOS_HD, drive = (i & 1) + 1;
        if (!q2e_slot_info[slot].populated) continue;
        esp_err_t err = a2_disk_mount(slot, drive, paths[i]);
        splash_drive(slot, drive, paths[i], err == ESP_OK ? "READY" : "FAILED");
        if (err != ESP_OK) {
            any_failed = true;
            s_status.mount_failed |= (uint8_t)(1u << i);
        }
    }
    s_restoring = false;
    gr_bar(DISK_Y, 100, any_failed ? BAR_ORANGE : BAR_GREEN);
    /* Persist the clean starting drive config right after a flash reset. */
    if (just_flashed) {
        a2_disk_save_config();
    }
    /* The Web UI re-reads the drives on this exact line (useApple.ts onBytes). */
    ESP_LOGI(TAG, LOG_DRIVES_MOUNTED);
    s_splash = false;

    /* No save on normal boot: a drive that failed to mount (card slow, file gone for now) stays in the config. */
    return ESP_OK;
}

bool a2_disk_splash_on(void)
{
    return board_cfg_splash();
}

void a2_disk_set_splash(bool on)
{
    board_cfg_set_splash(on);
    disk_mux_ensure();
    if (s_disk_mux && xSemaphoreTake(s_disk_mux, portMAX_DELAY) == pdTRUE) {
        s_splash_on = on;
        a2_disk_save_config();       /* keep A2CONFIG.TXT in sync for visibility */
        xSemaphoreGive(s_disk_mux);
    }
}

void a2_disk_splash_wifi(bool connected)
{
    s_wifi_state = connected ? 1 : 2;
    fb_lock();
    if (s_fb) {
        splash_dot_wifi(connected ? FB_GREEN : FB_RED);
    }
    fb_unlock();
}

/* The board's address on the splash, so the user knows where the Web UI is.
 * In the wordmark area (y 0..IP_AREA_H-1) the title moves up into the top
 * TITLE_H rows and a QR code of the URL, with the address in large digits,
 * fills the rest; the CPU release waits SPLASH_IP_HOLD_MS so there is time to
 * read or scan it.  Every "http://a.b.c.d/" fits QR version 2: 2 x (25 + 4) =
 * 58 rows, exactly IP_AREA_H - TITLE_H. */
enum { IP_AREA_H = 88, TITLE_H = 30, SPLASH_IP_HOLD_MS = 5000 };
static TickType_t s_ip_tick;    /* when the address went up; 0 = not shown */

static void px_on(uint8_t rows[][40], int x, int y)
{
    if (x >= 0 && x < 280 && y >= 0 && y < IP_AREA_H) rows[y][x / 7] |= 1u << (x % 7);
}

void a2_disk_splash_ap(const char *ssid, const char *pass, const char *ip)
{
    fb_lock();
    if (!s_splash_on || !s_fb || !pass[0]) { fb_unlock(); return; }
    char join[96], code[40];
    snprintf(join, sizeof join, "WIFI:T:WPA;S:%s;P:%s;;", ssid, pass);
    snprintf(code, sizeof code, "%s", pass);
    const char *lines[3] = { ssid, code, ip };
    fb_qr_box(join, lines);
    ESP_LOGI(TAG, "Splash shows the access point \"%s\" (pass \"%s\")", ssid, pass);
    s_ip_tick = xTaskGetTickCount();
    fb_unlock();
}

void a2_disk_splash_ip(const char *ip)
{
    fb_lock();
    if (!s_splash_on) { fb_unlock(); return; }
    /* 3 x 5 digits, row-major from bit 14; drawn 3x so every stroke is white */
    static const uint16_t font[10] = { 0x7B6F, 0x2C97, 0x73E7, 0x73CF, 0x5BC9,
                                       0x79CF, 0x79EF, 0x7249, 0x7BEF, 0x7BCF };
    static uint8_t rows[IP_AREA_H][40];
    static uint8_t qr[qrcodegen_BUFFER_LEN_FOR_VERSION(2)], tmp[sizeof qr];
    char url[32];
    snprintf(url, sizeof url, "http://%s/", ip);
    if (s_fb) {
        /* The QR carries the code after '#', which the browser keeps to itself:
         * a phone that scans it is signed in.  A PC types the code once. */
        char link[64], code[16] = "";
        if (board_cfg_auth_on()) {
            snprintf(link, sizeof link, "http://%s/#t=%s", ip, board_cfg_token());
            snprintf(code, sizeof code, "CODE %s", board_cfg_token());
        } else {
            snprintf(link, sizeof link, "%s", url);
        }
        const char *lines[3] = { ip, code[0] ? code : NULL, NULL };
        fb_qr_box(link, lines);
        ESP_LOGI(TAG, "Splash shows %s", url);
        s_ip_tick = xTaskGetTickCount();
        fb_unlock();
        return;
    }
    memset(rows, 0, sizeof rows);

    /* The title: the artwork's first lit row lands on row 2. */
    int top = 0;
    while (top < IP_AREA_H) {
        const uint8_t *a = art_row(top);
        int ink = 0;
        for (int i = 0; i < 40; i++) ink |= a[i] & 0x7F;
        if (ink) break;
        top++;
    }
    const int from = top > 2 ? top - 2 : 0;
    for (int y = 0; y < TITLE_H && from + y < IP_AREA_H; y++) memcpy(rows[y], art_row(from + y), 40);

    int x = 14, ty = TITLE_H + (IP_AREA_H - TITLE_H - 15) / 2;
    if (qrcodegen_encodeText(url, tmp, qr, qrcodegen_Ecc_MEDIUM, 1, 2, qrcodegen_Mask_AUTO, true)) {
        /* Light modules white, dark ones black, 2 x 2 pixels each, with a
         * 2-module white quiet zone: a phone needs the light border the
         * black screen does not give. getModule reads light out of range. */
        const int n = qrcodegen_getSize(qr), side = 2 * (n + 4), y0 = TITLE_H;
        for (int my = -2; my < n + 2; my++)
            for (int mx = -2; mx < n + 2; mx++)
                if (!qrcodegen_getModule(qr, mx, my))
                    for (int d = 0; d < 4; d++)
                        px_on(rows, x + 2 * (mx + 2) + (d & 1), y0 + 2 * (my + 2) + (d >> 1));
        x += side + 14;
        ty = y0 + (side - 15) / 2;
    }
    for (const char *p = ip; *p; p++) {
        const bool dot = *p == '.';
        if (!dot && (*p < '0' || *p > '9')) continue;
        const uint16_t g = dot ? 0x0004 : font[*p - '0'];   /* the dot: bottom row, left column */
        for (int r = 0; r < 5; r++)
            for (int c = 0; c < 3; c++)
                if ((g >> (14 - r * 3 - c)) & 1)
                    for (int d = 0; d < 9; d++) px_on(rows, x + c * 3 + d % 3, ty + r * 3 + d / 3);
        x += dot ? 6 : 12;
    }
    for (int y = 0; y < IP_AREA_H; y++) splash_scanline(y, rows[y]);
    ESP_LOGI(TAG, "Splash shows %s", url);
    s_ip_tick = xTaskGetTickCount();
    fb_unlock();
}

void a2_disk_splash_note(int bar, const char *text)
{
    fb_lock();
    if (!s_fb) { fb_unlock(); return; }
    if (bar == 0) {
        snprintf(s_splash_disk, sizeof s_splash_disk, "%s", text ? text : "");
    } else if (bar == 1) {
        snprintf(s_splash_net, sizeof s_splash_net, "%s", text ? text : "");
    } else if (bar == 2) {
        snprintf(s_splash_time, sizeof s_splash_time, "%s", text ? text : "");
    }
    char line[128];
    if (s_splash_disk[0]) {
        if (s_splash_net[0]) {
            snprintf(line, sizeof line, "%s | %s", s_splash_disk, s_splash_net);
        } else {
            snprintf(line, sizeof line, "%s", s_splash_disk);
        }
    } else if (s_splash_time[0]) {
        snprintf(line, sizeof line, "%s  %s", s_splash_net, s_splash_time);
    } else {
        snprintf(line, sizeof line, "%s", s_splash_net);
    }
    if (strlen(line) > FB_NOTE_CHARS) line[FB_NOTE_CHARS] = '\0';
    fb_rect(FB_LABEL_X, FB_NOTE_Y, FB_CLEAR_X - 10 - FB_LABEL_X, 16, FB_BLACK);
    fb_text(FB_LABEL_X, FB_NOTE_Y, line, s_splash_disk[0] ? FB_ORANGE : FB_FRAME);
    fb_send_lines(FB_NOTE_Y, FB_NOTE_Y + 16);
    fb_unlock();
}

void a2_disk_splash_ntp(bool synced)
{
    s_ntp_state = synced ? 1 : 2;
    fb_lock();
    if (s_fb) {
        splash_dot_ntp(synced ? FB_GREEN : FB_ORANGE);
    }
    fb_unlock();
    if (!s_bars_done) return;                        /* no splash: nothing to wait for */
    xSemaphoreTake(s_bars_done, portMAX_DELAY);     /* final bars drawn before the release */
    vSemaphoreDelete(s_bars_done);
    s_bars_done = NULL;
}

void a2_disk_splash_usb(bool gamepad, bool keyboard, bool mouse, bool fault)
{
    fb_lock();
    if (s_fb) {
        splash_dot_usb(gamepad, keyboard, mouse, fault);
    }
    fb_unlock();
}

void a2_disk_boot(void)
{
    // Release the CPU through the FPGA handshake.  That is a cold start: the
    // FPGA clears the //e's warm-start vector while the CPU is held, so the
    // ROM rescans the slots -- Slot 7 ProDOS HD, then Slot 6 Disk II, then the
    // Applesoft BASIC ']' prompt.
    vTaskDelay(pdMS_TO_TICKS(150));
    if (s_ip_tick) {    /* leave the address up long enough to read or scan */
        const TickType_t up = xTaskGetTickCount() - s_ip_tick;
        const TickType_t hold = pdMS_TO_TICKS((!sd_test_mounted() && !a2_rom_fatal()) ? 5000 : SPLASH_IP_HOLD_MS);
        if (up < hold) vTaskDelay(hold - up);
        s_ip_tick = 0;
    } else if (!sd_test_mounted() && !a2_rom_fatal()) {
        /* Hold splash 5 s so the user clearly sees "NO SD CARD (J_SD1)" before BASIC boots. */
        vTaskDelay(pdMS_TO_TICKS(5000));
    }
    /* The No-Slot Clock must hold the battery-backed time before the ROM scan
     * can knock on it, so push it while the CPU is still held in reset. */
    if (rtc_send_to_fpga() != ESP_OK) {
        ESP_LOGW(TAG, "No-Slot Clock has no time yet");
    }
    rtc_fpga_sync_start();
    fb_lock();
    if (s_fb) {     /* the FPGA drops the framebuffer when the CPU runs; nothing draws on it now */
        uint8_t *fb = s_fb;
        s_fb = NULL;
        heap_caps_free(fb);
    }
    fb_unlock();
    if (a2_rom_fatal()) {
        /* Released, it would run from a blank ROM: keep the splash and its error up instead. */
        ESP_LOGE(TAG, "ROM error: the CPU stays held. Flash the bundle again with the ROM dumps beside it.");
        return;
    }
    ESP_LOGI(TAG, "Drives mounted. Releasing the CPU (cold start: warm-start vector cleared)...");
    a2_sys_run();
}
