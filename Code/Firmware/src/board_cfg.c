/*
 * board_cfg.c - board settings that outlive a power cycle (NVS "board").
 *
 * The HDMI video setting is one byte so a mode and a scanline level cannot
 * half-apply (Q2E_VCFG, q2e_video.h).  A saved value is pushed into the SPI
 * task's wanted register, which resends it until the FPGA echoes it, so the
 * setting also survives an FPGA reload.
 */
#include "board_cfg.h"

#include <ctype.h>
#include <string.h>
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "esp_log.h"
#include "nvs.h"
#include "nvs_flash.h"
#include "esp_random.h"
#include "a2_web_input.h"
#include "q2e_protocol.h"
#include "q2e_video.h"
#include "copper_defaults.h"
#include "q2e_cards_cfg.h"

static const char *TAG = "board_cfg";

#define NVS_NAMESPACE "board"
#define NVS_KEY_VCFG  "vcfg"
#define NVS_KEY_ACFG  "acfg"
#define NVS_KEY_SPD   "spd"
#define NVS_KEY_RAM   "ram"
#define NVS_KEY_TZ    "tz"
#define NVS_KEY_TOKEN "atoken"
/* 1 = HTTP needs the token, 0 = open; absent = off (the default).  Renamed from
 * "aauth", which firmware before decision 56 wrote as 1 on every first boot: a
 * board updated from it would otherwise keep the old mandatory default. */
#define NVS_KEY_AUTH    "aauth2"
#define NVS_KEY_SPLASH  "splash"
#define NVS_KEY_FLSHRST "flshrst"

static uint8_t s_vcfg = Q2E_VCFG(Q2E_PROFILE_VMODE, Q2E_PROFILE_SCANL);   /* the profile's "settings" (Off/0% unless it says otherwise) */
static uint8_t s_acfg = Q2E_ACFG_DEFAULT; /* drive_sound=on, analog_audio=on */
static uint8_t s_spd  = (Q2E_PROFILE_SPEED & Q2E_SPD_MASK) | Q2E_SPD_SLOW_DISK;  /* the profile's speed, slow for the drive */
static uint8_t s_ram  = Q2E_PROFILE_RAM;       /* the profile's RamWorks III size (Q2E_RAM_*) */
static int8_t  s_tz   = COPPER_RTC_TZ_HOURS;   /* the RTC's wall-clock offset from UTC */
static bool    s_splash_on = true;             /* boot splash on by default */
static bool    s_splash_stored = false;        /* true if NVS already holds NVS_KEY_SPLASH */
static bool    s_just_flashed = false;         /* one-shot: true only on first boot after flash */
static char    s_token_bufs[2][A2_TOKEN_LEN + 1];
static uint8_t s_token_idx = 0;
static const char *volatile s_token_ptr = s_token_bufs[0];
static bool    s_auth_on = false;  /* optional by default */
static StaticSemaphore_t s_cfg_mux_buf;
static SemaphoreHandle_t s_cfg_mux;
static portMUX_TYPE s_cfg_init_mux = portMUX_INITIALIZER_UNLOCKED;

static void token_publish(const char *token)
{
    const uint8_t next = s_token_idx ^ 1u;
    snprintf(s_token_bufs[next], sizeof s_token_bufs[next], "%s", token ? token : "");
    __sync_synchronize();
    s_token_ptr = s_token_bufs[next];
    s_token_idx = next;
}

static void cfg_lock(void)
{
    if (!s_cfg_mux) {
        portENTER_CRITICAL(&s_cfg_init_mux);
        if (!s_cfg_mux) s_cfg_mux = xSemaphoreCreateMutexStatic(&s_cfg_mux_buf);
        portEXIT_CRITICAL(&s_cfg_init_mux);
    }
    if (s_cfg_mux) xSemaphoreTake(s_cfg_mux, portMAX_DELAY);
}

static void cfg_unlock(void)
{
    if (s_cfg_mux) xSemaphoreGive(s_cfg_mux);
}

static void token_generate(char *out);
static esp_err_t token_store(const char *token, bool auth);

/* The RTC stores local wall time, so the offset is a user setting, not a build
 * constant: it used to be a fixed +8 with no way to change it. */
static int8_t tz_clamp(int tz)
{
    return (int8_t)(tz < -12 ? -12 : tz > 14 ? 14 : tz);
}

/* A stored value the FPGA cannot mean reads as Off/Off rather than 5..7. */
static uint8_t vcfg_clamp(uint8_t vcfg)
{
    if (Q2E_VCFG_VMODE(vcfg) >= Q2E_VMODE_COUNT) return 0;
    return Q2E_VCFG(Q2E_VCFG_VMODE(vcfg), Q2E_VCFG_SCANL(vcfg));
}

/* A stored speed outside the ladder (or below Q2E_SPD_COUNT) reads as 1.023 MHz;
 * the auto-slow flag is kept whatever the rate says. */
static uint8_t spd_clamp(uint8_t spd)
{
    const uint8_t rate = spd & Q2E_SPD_MASK;
    const uint8_t slow = spd & Q2E_SPD_SLOW_DISK;
    return (uint8_t)((rate >= Q2E_SPD_COUNT ? Q2E_SPD_1M : rate) | slow);
}

static uint8_t ram_clamp(uint8_t ram)
{
    return (ram < Q2E_RAM_COUNT) ? ram : Q2E_RAM_16M;
}

esp_err_t board_cfg_init(void)
{
    cfg_lock();
    /* Idempotent: wifi_ntp_init() calls this again later and gets ESP_OK. */
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_ERROR_CHECK(nvs_flash_erase());
        err = nvs_flash_init();
    }
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "NVS init: %s", esp_err_to_name(err));
        cfg_unlock();
        return err;
    }

    nvs_handle_t h;
    err = nvs_open(NVS_NAMESPACE, NVS_READWRITE, &h);
    if (err == ESP_OK) {
        uint8_t flshrst = 0;
        if (nvs_get_u8(h, NVS_KEY_FLSHRST, &flshrst) == ESP_OK && flshrst != 0) {
            /* First boot after flashing a profile: clear the one-shot flag and
             * reset machine settings to this profile's starting defaults.
             * Board/network identity (Wi-Fi, TZ, API token/auth, splash) is preserved. */
            s_just_flashed = true;
            nvs_set_u8(h, NVS_KEY_FLSHRST, 0);
            nvs_erase_key(h, NVS_KEY_VCFG);
            nvs_erase_key(h, NVS_KEY_ACFG);
            nvs_erase_key(h, NVS_KEY_SPD);
            nvs_erase_key(h, NVS_KEY_RAM);
            nvs_commit(h);
            ESP_LOGI(TAG, "First boot after flash: machine settings reset to profile '%s' defaults", Q2E_PROFILE_NAME);
        }

        if (!s_just_flashed) {
            uint8_t stored = 0;
            if (nvs_get_u8(h, NVS_KEY_VCFG, &stored) == ESP_OK) s_vcfg = vcfg_clamp(stored);
            uint8_t acfg_stored = Q2E_ACFG_DEFAULT;
            if (nvs_get_u8(h, NVS_KEY_ACFG, &acfg_stored) == ESP_OK) {
                /* Legacy 2-bit NVS values lack bit 7; keep HDMI audio ON when upgrading. */
                if (acfg_stored & 0x80) s_acfg = acfg_stored & Q2E_ACFG_MASK;
                else s_acfg = (acfg_stored & Q2E_TEL_DSKF_ACFG_MASK) | Q2E_ACFG_HDMI_AUDIO;
            }
            uint8_t spd_stored = s_spd;
            if (nvs_get_u8(h, NVS_KEY_SPD, &spd_stored) == ESP_OK) s_spd = spd_clamp(spd_stored);
            uint8_t ram_stored = s_ram;
            if (nvs_get_u8(h, NVS_KEY_RAM, &ram_stored) == ESP_OK) s_ram = ram_clamp(ram_stored);
        }

        int8_t tz = s_tz;
        if (nvs_get_i8(h, NVS_KEY_TZ, &tz) == ESP_OK) s_tz = tz_clamp(tz);
        uint8_t sp = 1;
        if (nvs_get_u8(h, NVS_KEY_SPLASH, &sp) == ESP_OK) {
            s_splash_on = (sp != 0);
            s_splash_stored = true;
        }
        char stored_tok[A2_TOKEN_LEN + 1] = "";
        size_t tlen = sizeof stored_tok;
        if (nvs_get_str(h, NVS_KEY_TOKEN, stored_tok, &tlen) == ESP_OK && strlen(stored_tok) == A2_TOKEN_LEN) {
            token_publish(stored_tok);
        } else {
            token_publish("");
        }
        uint8_t auth = 0;
        if (nvs_get_u8(h, NVS_KEY_AUTH, &auth) == ESP_OK) s_auth_on = auth != 0;
        else s_auth_on = false;
        nvs_close(h);
    } else if (err == ESP_ERR_NVS_NOT_FOUND) {
        err = ESP_OK;   /* no saved setting yet: the profile's defaults stand */
    } else {
        ESP_LOGW(TAG, "NVS open: %s", esp_err_to_name(err));
    }

    /* First boot: make a token, so one exists the moment `auth on` (or the Web UI)
     * turns the requirement on -- an enforced empty token would lock HTTP out. */
    if (!s_token_ptr[0]) {
        char fresh[A2_TOKEN_LEN + 1];
        token_generate(fresh);
        if (token_store(fresh, s_auth_on) != ESP_OK) {
            ESP_LOGE(TAG, "Could not save the API token: the web API stays closed");
            token_publish("");
        }
    }

    a2_video_set_wanted(s_vcfg);
    a2_audio_set_wanted(s_acfg);
    a2_speed_set_wanted(s_spd);
    a2_ram_set_wanted(s_ram);
    ESP_LOGI(TAG, "Video setting: %s %d%%, Audio: drive=%d analog=%d hdmi=%d, CPU: %s%s, RamWorks: %s, RTC offset UTC%+d",
             q2e_vmode_name(Q2E_VCFG_VMODE(s_vcfg)),
             q2e_scanl_percent(Q2E_VCFG_SCANL(s_vcfg)),
             (s_acfg & Q2E_ACFG_DRIVE_SOUND) != 0,
             (s_acfg & Q2E_ACFG_ANALOG_AUDIO) != 0,
             (s_acfg & Q2E_ACFG_HDMI_AUDIO) != 0,
             board_cfg_spd_name(s_spd & Q2E_SPD_MASK),
             (s_spd & Q2E_SPD_SLOW_DISK) ? " (1.023 MHz while the drive runs)" : "",
             board_cfg_ram_name(s_ram), s_tz);
    if (s_auth_on) {
        /* Printed, not stored quietly: it is the only way in over the network,
         * and the console that prints it is USB (physical access). */
        ESP_LOGW(TAG, "Web API token: %s  (send it as X-A2-Token; `auth` on the console)", s_token_ptr);
    } else {
        ESP_LOGW(TAG, "Web API token is NOT required (`auth on` to enable it)");
    }
    cfg_unlock();
    return err;
}

uint8_t board_cfg_vcfg(void)
{
    return s_vcfg;
}

esp_err_t board_cfg_set_vcfg(uint8_t vcfg)
{
    const uint8_t value = vcfg_clamp(vcfg);

    cfg_lock();
    nvs_handle_t h;
    esp_err_t err = nvs_open(NVS_NAMESPACE, NVS_READWRITE, &h);
    if (err == ESP_OK) {
        err = nvs_set_u8(h, NVS_KEY_VCFG, value);
        if (err == ESP_OK) err = nvs_commit(h);
        nvs_close(h);
    }
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "saving the video setting: %s", esp_err_to_name(err));
        cfg_unlock();
        return err;
    }

    s_vcfg = value;
    a2_video_set_wanted(value);
    cfg_unlock();
    ESP_LOGI(TAG, "Video setting saved: %s %d%%", q2e_vmode_name(Q2E_VCFG_VMODE(value)),
             q2e_scanl_percent(Q2E_VCFG_SCANL(value)));
    return ESP_OK;
}

uint8_t board_cfg_acfg(void)
{
    return s_acfg;
}

esp_err_t board_cfg_set_acfg(uint8_t acfg)
{
    const uint8_t value = acfg & Q2E_ACFG_MASK;

    cfg_lock();
    nvs_handle_t h;
    esp_err_t err = nvs_open(NVS_NAMESPACE, NVS_READWRITE, &h);
    if (err == ESP_OK) {
        err = nvs_set_u8(h, NVS_KEY_ACFG, (uint8_t)(value | 0x80));
        if (err == ESP_OK) err = nvs_commit(h);
        nvs_close(h);
    }
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "saving the audio setting: %s", esp_err_to_name(err));
        cfg_unlock();
        return err;
    }

    s_acfg = value;
    a2_audio_set_wanted(value);
    cfg_unlock();
    ESP_LOGI(TAG, "Audio setting saved: drive=%d analog=%d hdmi=%d",
             (value & Q2E_ACFG_DRIVE_SOUND) != 0,
             (value & Q2E_ACFG_ANALOG_AUDIO) != 0,
             (value & Q2E_ACFG_HDMI_AUDIO) != 0);
    return ESP_OK;
}

uint8_t board_cfg_spd(void)
{
    return s_spd;
}

esp_err_t board_cfg_set_spd(uint8_t spd)
{
    const uint8_t value = spd_clamp(spd);

    cfg_lock();
    nvs_handle_t h;
    esp_err_t err = nvs_open(NVS_NAMESPACE, NVS_READWRITE, &h);
    if (err == ESP_OK) {
        err = nvs_set_u8(h, NVS_KEY_SPD, value);
        if (err == ESP_OK) err = nvs_commit(h);
        nvs_close(h);
    }
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "saving the CPU speed: %s", esp_err_to_name(err));
        cfg_unlock();
        return err;
    }

    s_spd = value;
    a2_speed_set_wanted(value);
    cfg_unlock();
    ESP_LOGI(TAG, "CPU speed saved: %s%s", board_cfg_spd_name(value & Q2E_SPD_MASK),
             (value & Q2E_SPD_SLOW_DISK) ? " (1.023 MHz while the drive runs)" : "");
    return ESP_OK;
}

const char *board_cfg_spd_name(uint8_t rate)
{
    switch (rate & Q2E_SPD_MASK) {
    case Q2E_SPD_1M:  return "1.023 MHz";
    case Q2E_SPD_358: return "3.58 MHz";
    case Q2E_SPD_716: return "7.16 MHz";
    default:          return "";
    }
}

bool board_cfg_spd_parse(const char *word, uint8_t *rate)
{
    if (!word || !rate) return false;
    if (!strcmp(word, "1") || !strcmp(word, "1mhz") || !strcmp(word, "off")) {
        *rate = Q2E_SPD_1M;
    } else if (!strcmp(word, "3.58") || !strcmp(word, "3.58mhz") || !strcmp(word, "358")) {
        *rate = Q2E_SPD_358;
    } else if (!strcmp(word, "7.16") || !strcmp(word, "7.16mhz") || !strcmp(word, "716")) {
        *rate = Q2E_SPD_716;
    } else {
        return false;
    }
    return true;
}

uint8_t board_cfg_ram(void)
{
    return s_ram;
}

esp_err_t board_cfg_set_ram(uint8_t ram)
{
    const uint8_t value = ram_clamp(ram);

    cfg_lock();
    nvs_handle_t h;
    esp_err_t err = nvs_open(NVS_NAMESPACE, NVS_READWRITE, &h);
    if (err == ESP_OK) {
        err = nvs_set_u8(h, NVS_KEY_RAM, value);
        if (err == ESP_OK) err = nvs_commit(h);
        nvs_close(h);
    }
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "saving the RamWorks size: %s", esp_err_to_name(err));
        cfg_unlock();
        return err;
    }

    s_ram = value;
    a2_ram_set_wanted(value);
    cfg_unlock();
    ESP_LOGI(TAG, "RamWorks III size saved: %s", board_cfg_ram_name(value));
    return ESP_OK;
}

const char *board_cfg_ram_name(uint8_t ram)
{
    switch (ram) {
    case Q2E_RAM_64K:  return "64KB";
    case Q2E_RAM_256K: return "256KB";
    case Q2E_RAM_512K: return "512KB";
    case Q2E_RAM_1M:   return "1MB";
    case Q2E_RAM_4M:   return "4MB";
    case Q2E_RAM_8M:   return "8MB";
    case Q2E_RAM_16M:  return "16MB";
    default:           return "16MB";
    }
}

bool board_cfg_ram_parse(const char *word, uint8_t *ram)
{
    if (!word || !ram) return false;
    char lc[16];
    size_t n = 0;
    for (const char *p = word; *p && n + 1 < sizeof lc; p++) {
        if (*p == ' ') continue;
        lc[n++] = (char)tolower((unsigned char)*p);
    }
    lc[n] = '\0';
    if (!strcmp(lc, "64") || !strcmp(lc, "64k") || !strcmp(lc, "64kb"))        *ram = Q2E_RAM_64K;
    else if (!strcmp(lc, "256") || !strcmp(lc, "256k") || !strcmp(lc, "256kb")) *ram = Q2E_RAM_256K;
    else if (!strcmp(lc, "512") || !strcmp(lc, "512k") || !strcmp(lc, "512kb")) *ram = Q2E_RAM_512K;
    else if (!strcmp(lc, "1") || !strcmp(lc, "1m") || !strcmp(lc, "1mb"))       *ram = Q2E_RAM_1M;
    else if (!strcmp(lc, "4") || !strcmp(lc, "4m") || !strcmp(lc, "4mb"))       *ram = Q2E_RAM_4M;
    else if (!strcmp(lc, "8") || !strcmp(lc, "8m") || !strcmp(lc, "8mb"))       *ram = Q2E_RAM_8M;
    else if (!strcmp(lc, "16") || !strcmp(lc, "16m") || !strcmp(lc, "16mb"))    *ram = Q2E_RAM_16M;
    else return false;
    return true;
}

int8_t board_cfg_tz(void)
{
    return s_tz;
}

/* ---- HTTP API token ------------------------------------------------------
 * The web API could destroy disk images and reboot the board with no
 * credential at all.  The token is per board, stored in NVS, and checked on
 * HTTP only: the USB console is physical access, so it stays open (which also
 * keeps the bench tools working).  Only the console can turn it off, so a
 * network client can never weaken it. */
const char *board_cfg_token(void)
{
    return s_token_ptr;
}

bool board_cfg_auth_on(void)
{
    return s_auth_on;
}

/* A2_TOKEN_LEN of 31 characters (4 = about 20 bits): no 0/O, 1/I/L to misread
 * off a TV.  A stored token of another length reads back empty at boot and is
 * replaced. */
static void token_generate(char *out)
{
    static const char abc[] = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
    for (int i = 0; i < A2_TOKEN_LEN; i++) out[i] = abc[esp_random() % (sizeof abc - 1)];
    out[A2_TOKEN_LEN] = '\0';
}

static esp_err_t token_store(const char *token, bool auth)
{
    nvs_handle_t h;
    esp_err_t err = nvs_open(NVS_NAMESPACE, NVS_READWRITE, &h);
    if (err != ESP_OK) return err;
    err = nvs_set_str(h, NVS_KEY_TOKEN, token);
    if (err == ESP_OK) err = nvs_set_u8(h, NVS_KEY_AUTH, auth ? 1 : 0);
    if (err == ESP_OK) err = nvs_commit(h);
    nvs_close(h);
    if (err == ESP_OK) {
        token_publish(token);
        s_auth_on = auth;
    }
    return err;
}

bool board_cfg_token_valid(const char *token)
{
    if (!token || strlen(token) != A2_TOKEN_LEN) return false;
    for (int i = 0; i < A2_TOKEN_LEN; i++)
        if (!isalnum((unsigned char)token[i])) return false;
    return true;
}

esp_err_t board_cfg_set_token(const char *token)
{
    if (!board_cfg_token_valid(token)) return ESP_ERR_INVALID_ARG;
    char clean[A2_TOKEN_LEN + 1];
    for (int i = 0; i < A2_TOKEN_LEN; i++) clean[i] = (char)toupper((unsigned char)token[i]);
    clean[A2_TOKEN_LEN] = '\0';
    cfg_lock();
    const esp_err_t err = token_store(clean, s_auth_on);
    if (err == ESP_OK) ESP_LOGW(TAG, "API token set: %s", s_token_ptr);
    cfg_unlock();
    return err;
}

esp_err_t board_cfg_rotate_token(void)
{
    char fresh[A2_TOKEN_LEN + 1];
    token_generate(fresh);
    cfg_lock();
    const esp_err_t err = token_store(fresh, s_auth_on);
    if (err == ESP_OK) ESP_LOGW(TAG, "API token rotated: %s", s_token_ptr);
    cfg_unlock();
    return err;
}

esp_err_t board_cfg_set_auth(bool on)
{
    /* Turned on with no token: make one, so the requirement never locks HTTP out. */
    char fresh[A2_TOKEN_LEN + 1];
    cfg_lock();
    if (on && !board_cfg_token_valid(s_token_ptr)) token_generate(fresh);
    else snprintf(fresh, sizeof fresh, "%s", s_token_ptr);
    const esp_err_t err = token_store(fresh, on);
    if (err == ESP_OK) ESP_LOGW(TAG, "API token %s", on ? "required" : "NOT required");
    cfg_unlock();
    return err;
}

esp_err_t board_cfg_set_tz(int tz)
{
    const int8_t value = tz_clamp(tz);
    cfg_lock();
    nvs_handle_t h;
    esp_err_t err = nvs_open(NVS_NAMESPACE, NVS_READWRITE, &h);
    if (err == ESP_OK) {
        err = nvs_set_i8(h, NVS_KEY_TZ, value);
        if (err == ESP_OK) err = nvs_commit(h);
        nvs_close(h);
    }
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "saving the timezone: %s", esp_err_to_name(err));
        cfg_unlock();
        return err;
    }
    s_tz = value;
    cfg_unlock();
    ESP_LOGI(TAG, "RTC offset saved: UTC%+d (no DST rule)", value);
    return ESP_OK;
}

bool board_cfg_splash(void)
{
    return s_splash_on;
}

bool board_cfg_splash_stored(void)
{
    return s_splash_stored;
}

esp_err_t board_cfg_set_splash(bool on)
{
    cfg_lock();
    nvs_handle_t h;
    esp_err_t err = nvs_open(NVS_NAMESPACE, NVS_READWRITE, &h);
    if (err == ESP_OK) {
        err = nvs_set_u8(h, NVS_KEY_SPLASH, on ? 1 : 0);
        if (err == ESP_OK) err = nvs_commit(h);
        nvs_close(h);
    }
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "saving splash setting: %s", esp_err_to_name(err));
        cfg_unlock();
        return err;
    }
    s_splash_on = on;
    s_splash_stored = true;
    cfg_unlock();
    ESP_LOGI(TAG, "Boot splash saved to NVS: %s", on ? "ON" : "OFF");
    return ESP_OK;
}

esp_err_t board_cfg_mark_flashed(void)
{
    cfg_lock();
    nvs_handle_t h;
    esp_err_t err = nvs_open(NVS_NAMESPACE, NVS_READWRITE, &h);
    if (err == ESP_OK) {
        err = nvs_set_u8(h, NVS_KEY_FLSHRST, 1);
        if (err == ESP_OK) err = nvs_commit(h);
        nvs_close(h);
    }
    cfg_unlock();
    if (err == ESP_OK) ESP_LOGI(TAG, "Marked one-shot flash reset for next boot");
    else ESP_LOGE(TAG, "marking flash reset: %s", esp_err_to_name(err));
    return err;
}

bool board_cfg_just_flashed(void)
{
    return s_just_flashed;
}

bool board_cfg_has_overrides(void)
{
    const uint8_t def_vcfg = Q2E_VCFG(Q2E_PROFILE_VMODE, Q2E_PROFILE_SCANL);
    const uint8_t def_spd  = (Q2E_PROFILE_SPEED & Q2E_SPD_MASK) | Q2E_SPD_SLOW_DISK;
    const uint8_t def_ram  = Q2E_PROFILE_RAM;
    return s_vcfg != def_vcfg || s_spd != def_spd || s_ram != def_ram || s_acfg != Q2E_ACFG_DEFAULT;
}

esp_err_t board_cfg_reset_to_profile(void)
{
    cfg_lock();
    nvs_handle_t h;
    esp_err_t err = nvs_open(NVS_NAMESPACE, NVS_READWRITE, &h);
    if (err == ESP_OK) {
        nvs_erase_key(h, NVS_KEY_VCFG);
        nvs_erase_key(h, NVS_KEY_ACFG);
        nvs_erase_key(h, NVS_KEY_SPD);
        nvs_erase_key(h, NVS_KEY_RAM);
        err = nvs_commit(h);
        nvs_close(h);
    }
    s_vcfg = Q2E_VCFG(Q2E_PROFILE_VMODE, Q2E_PROFILE_SCANL);
    s_acfg = Q2E_ACFG_DEFAULT;
    s_spd  = (Q2E_PROFILE_SPEED & Q2E_SPD_MASK) | Q2E_SPD_SLOW_DISK;
    s_ram  = Q2E_PROFILE_RAM;
    a2_video_set_wanted(s_vcfg);
    a2_audio_set_wanted(s_acfg);
    a2_speed_set_wanted(s_spd);
    a2_ram_set_wanted(s_ram);
    cfg_unlock();
    ESP_LOGI(TAG, "Machine settings reset to profile '%s' defaults", Q2E_PROFILE_NAME);
    return err;
}
