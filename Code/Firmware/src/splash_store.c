/* splash_store.c - see splash_store.h.
 *
 * One SPIFFS partition, one file.  The partition already existed in
 * partitions.csv ("storage", 4 MB) but nothing used it.
 */
#include "splash_store.h"

#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "esp_log.h"
#include "esp_spiffs.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"

static const char *TAG = "splash_store";

#define PART_LABEL "storage"
#define BASE_PATH  "/spiffs"
#define ART_PATH   BASE_PATH "/splash.hgr"
#define TMP_PATH   ART_PATH ".tmp"

static bool s_mounted;
static SemaphoreHandle_t s_mux;      /* mount once, and one writer at a time */

bool splash_store_init(void)
{
    if (s_mounted) return true;
    /* Two first calls (boot, and an HTTP handler) both used to register the VFS;
     * the loser got ESP_ERR_INVALID_STATE and left s_mounted false, so the API
     * reported "no splash storage" for the rest of the boot. */
    if (!s_mux) {
        static portMUX_TYPE mux_init = portMUX_INITIALIZER_UNLOCKED;
        portENTER_CRITICAL(&mux_init);
        if (!s_mux) {
            static StaticSemaphore_t mux_buf;
            s_mux = xSemaphoreCreateMutexStatic(&mux_buf);
        }
        portEXIT_CRITICAL(&mux_init);
    }
    if (s_mux && xSemaphoreTake(s_mux, pdMS_TO_TICKS(5000)) != pdTRUE) return false;

    bool ok = s_mounted;
    if (!ok) {
        esp_vfs_spiffs_conf_t cfg = {
            .base_path              = BASE_PATH,
            .partition_label        = PART_LABEL,
            .max_files              = 4,
            /* Mount as-is first.  Formatting is a last resort with a warning, not
             * the default reaction to a transient failure (it used to wipe the
             * saved artwork from a read path).  A virgin partition has to be
             * formatted once, or the feature never works at all. */
            .format_if_mount_failed = false,
        };
        esp_err_t err = esp_vfs_spiffs_register(&cfg);
        if (err == ESP_ERR_INVALID_STATE) {
            err = ESP_OK;                                  /* another task won the race */
        } else if (err != ESP_OK) {
            ESP_LOGW(TAG, "SPIFFS (%s) did not mount (%s): formatting it once", PART_LABEL, esp_err_to_name(err));
            cfg.format_if_mount_failed = true;
            err = esp_vfs_spiffs_register(&cfg);
        }
        if (err != ESP_OK) {
            ESP_LOGE(TAG, "SPIFFS (%s) mount failed: %s", PART_LABEL, esp_err_to_name(err));
        } else {
            size_t total = 0, used = 0;
            if (esp_spiffs_info(PART_LABEL, &total, &used) == ESP_OK)
                ESP_LOGI(TAG, "SPIFFS at %s: %u/%u bytes used", BASE_PATH, (unsigned)used, (unsigned)total);
            s_mounted = true;
            ok = true;
        }
    }
    if (s_mux) xSemaphoreGive(s_mux);
    return ok;
}

size_t splash_store_size(void)
{
    if (s_mux && xSemaphoreTake(s_mux, pdMS_TO_TICKS(5000)) != pdTRUE) return 0;
    struct stat st;
    const size_t sz = (stat(ART_PATH, &st) == 0) ? (size_t)st.st_size : 0;
    if (s_mux) xSemaphoreGive(s_mux);
    return sz;
}

bool splash_store_present(void)
{
    return splash_store_size() == SPLASH_ART_BYTES;
}

bool splash_store_read(uint8_t *out, size_t len)
{
    if (!s_mounted || !out || len != SPLASH_ART_BYTES) return false;
    if (s_mux && xSemaphoreTake(s_mux, pdMS_TO_TICKS(5000)) != pdTRUE) return false;

    FILE *f = fopen(ART_PATH, "rb");
    if (!f) {
        if (s_mux) xSemaphoreGive(s_mux);
        return false;
    }

    uint8_t extra;
    const bool ok = fread(out, 1, len, f) == len && fread(&extra, 1, 1, f) == 0;
    fclose(f);
    if (s_mux) xSemaphoreGive(s_mux);
    if (!ok) ESP_LOGW(TAG, "%s is not exactly %d bytes", ART_PATH, (int)len);
    return ok;
}

bool splash_store_write(const uint8_t *in, size_t len)
{
    if (!s_mounted || !in || len != SPLASH_ART_BYTES) return false;
    if (s_mux && xSemaphoreTake(s_mux, pdMS_TO_TICKS(5000)) != pdTRUE) return false;

    FILE *f = fopen(TMP_PATH, "wb");
    if (!f) {
        ESP_LOGE(TAG, "cannot create %s", TMP_PATH);
        if (s_mux) xSemaphoreGive(s_mux);
        return false;
    }
    bool ok = fwrite(in, 1, len, f) == len;
    ok = (fclose(f) == 0) && ok;
    if (ok) {
        /* The old artwork stays as .bak until the new one is in place: SPIFFS
         * refuses a rename onto an existing name, and the old unlink-then-rename
         * lost both copies if the rename then failed. */
        static const char k_bak[] = ART_PATH ".bak";
        unlink(k_bak);
        const bool had_old = rename(ART_PATH, k_bak) == 0;
        if (rename(TMP_PATH, ART_PATH) != 0) {
            if (had_old) rename(k_bak, ART_PATH);
            ok = false;
        } else if (had_old) {
            unlink(k_bak);
        }
    }
    if (!ok) {
        unlink(TMP_PATH);
        ESP_LOGE(TAG, "splash write failed: partition full?");
        if (s_mux) xSemaphoreGive(s_mux);
        return false;
    }
    if (s_mux) xSemaphoreGive(s_mux);
    ESP_LOGI(TAG, "splash artwork replaced (%d bytes)", (int)len);
    return true;
}

bool splash_store_clear(void)
{
    if (!s_mounted) return false;
    if (s_mux && xSemaphoreTake(s_mux, pdMS_TO_TICKS(5000)) != pdTRUE) return false;
    struct stat st;
    const bool ok = (unlink(ART_PATH) == 0 || stat(ART_PATH, &st) != 0);
    if (s_mux) xSemaphoreGive(s_mux);
    if (!ok) {
        ESP_LOGE(TAG, "cannot delete %s", ART_PATH);
        return false;
    }
    ESP_LOGI(TAG, "custom splash artwork deleted; built-in stays in use");
    return true;
}
