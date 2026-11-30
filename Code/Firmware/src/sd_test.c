/*
 * sd_test - microSD bring-up test, SDMMC host in 1-bit mode (PRD 13).
 */
#include "sd_test.h"

#include <string.h>
#include <dirent.h>
#include <sys/unistd.h>

#include "esp_log.h"
#include "esp_vfs_fat.h"
#include "sdmmc_cmd.h"
#include "driver/sdmmc_host.h"
#include "driver/gpio.h"

#include "boards_pins.h"

static const char *TAG = "copper_sd";

#define SD_MOUNT_POINT    "/sdcard"
#define SD_TEST_FILE      SD_MOUNT_POINT "/q2e_sd_test.txt"
#define SD_MAX_FILES      8

/* Set once this boot has mounted /sdcard: the boot test (main.c) and the
 * self-test row both call sd_test_run(), and only the first may mount. */
static bool s_mounted = false;

bool sd_test_mounted(void)
{
    return s_mounted;
}

esp_err_t sd_test_run(void)
{
    /* Card-detect switch: input with pull-up, closes to GND (low = inserted). */
    const gpio_config_t cd_in = {
        .pin_bit_mask = 1ULL << PIN_SD_CD,
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_ENABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    if (gpio_config(&cd_in) != ESP_OK) {
        ESP_LOGE(TAG, "Could not configure SD_CD (GPIO 4)");
        return ESP_FAIL;
    }

    if (gpio_get_level(PIN_SD_CD) != 0) {
        ESP_LOGW(TAG, "SD_CD high: no card detected (GPIO 4), skipping SD test");
        return ESP_ERR_NOT_FOUND;
    }
    ESP_LOGI(TAG, "SD_CD low: card detected");

    sdmmc_host_t host = SDMMC_HOST_DEFAULT();
    /* |= not =: SDMMC_HOST_DEFAULT() also carries SDMMC_HOST_FLAG_DEINIT_ARG,
     * and clearing it made the stack call host->deinit() without its slot
     * argument, which indexes an out-of-bounds slot handle. */
    host.flags &= (uint32_t)~(SDMMC_HOST_FLAG_4BIT | SDMMC_HOST_FLAG_8BIT);
    host.flags |= SDMMC_HOST_FLAG_1BIT; /* PRD: 1-bit mode, CLK/CMD/D0 only */
    host.max_freq_khz = SDMMC_FREQ_DEFAULT; /* 20 MHz; probing starts at 400 kHz */

    sdmmc_slot_config_t slot = SDMMC_SLOT_CONFIG_DEFAULT();
    slot.width = 1;
    slot.clk = PIN_SD_CLK;
    slot.cmd = PIN_SD_CMD;
    slot.d0 = PIN_SD_D0;
    /* Socket has external 10k pull-ups (CMD, D1-D3); internal ones as backup. */
    slot.flags |= SDMMC_SLOT_FLAG_INTERNAL_PULLUP;

    const esp_vfs_fat_mount_config_t mount_cfg = {
        .max_files = SD_MAX_FILES,
        .format_if_mount_failed = false, /* never format the user's card */
        .allocation_unit_size = 16 * 1024,
    };

    static sdmmc_card_t s_card; /* large struct: keep off the stack */
    sdmmc_card_t *card = &s_card;
    if (s_mounted) {
        /* The boot test (main.c, OTHER_BOOT_TESTS) already mounted the card and
         * handed it to the disk stack.  Mounting again cannot work: the SDMMC
         * host is initialised, so esp_vfs_fat_sdmmc_mount returns
         * ESP_ERR_INVALID_STATE ("slot is not available").  Verify the live
         * mount instead. */
        ESP_LOGI(TAG, "Already mounted; verifying the existing /sdcard mount");
        DIR *d = opendir(SD_MOUNT_POINT);
        if (d == NULL) {
            ESP_LOGE(TAG, "/sdcard was mounted earlier but is not readable now");
            return ESP_ERR_INVALID_STATE;
        }
        closedir(d);
    } else {
        ESP_LOGI(TAG, "Mounting SD card (SDMMC, 1-bit, CLK %d / CMD %d / D0 %d)",
                 PIN_SD_CLK, PIN_SD_CMD, PIN_SD_D0);
        esp_err_t err = esp_vfs_fat_sdmmc_mount(SD_MOUNT_POINT, &host, &slot,
                                                &mount_cfg, &card);
        if (err != ESP_OK) {
            ESP_LOGE(TAG, "SD mount failed (%s). Check card, socket and pull-ups.",
                     esp_err_to_name(err));
            return err;
        }
        s_mounted = true;
        ESP_LOGI(TAG, "Filesystem mounted at %s", SD_MOUNT_POINT);
        sdmmc_card_print_info(stdout, card);
    }

    /* Write/read round-trip. */
    static const char k_payload[] = "Q2e SD test - Copper was here\n";
    ESP_LOGI(TAG, "Writing %s", SD_TEST_FILE);
    FILE *f = fopen(SD_TEST_FILE, "w");
    if (f == NULL) {
        ESP_LOGE(TAG, "Open for write failed");
        return ESP_FAIL;
    }
    fputs(k_payload, f);
    /* A full or write-protected card must read as a write failure, not as a
     * read-back mismatch. */
    if (ferror(f) != 0) {
        ESP_LOGE(TAG, "Write failed (card full or read-only?)");
        fclose(f);
        return ESP_FAIL;
    }
    if (fclose(f) != 0) {
        ESP_LOGE(TAG, "Close after write failed");
        return ESP_FAIL;
    }

    char line[64] = "";
    ESP_LOGI(TAG, "Reading back");
    f = fopen(SD_TEST_FILE, "r");
    if (f == NULL) {
        ESP_LOGE(TAG, "Open for read failed");
        return ESP_FAIL;
    }
    char *got = fgets(line, sizeof(line), f);
    fclose(f);
    if (got == NULL || strcmp(line, k_payload) != 0) {
        ESP_LOGE(TAG, "Read-back mismatch: '%s'", line);
        return ESP_FAIL;
    }
    ESP_LOGI(TAG, "Write/read round-trip OK");

    /* PRD 13: bitstreams live in /fpga on the card. */
    DIR *dir = opendir(SD_MOUNT_POINT "/fpga");
    if (dir != NULL) {
        int count = 0;
        struct dirent *ent;
        while ((ent = readdir(dir)) != NULL) {
            if (count < 8) {
                ESP_LOGI(TAG, "/fpga: %s", ent->d_name);
            }
            count++;
        }
        closedir(dir);
        ESP_LOGI(TAG, "/fpga holds %d entr%s", count, count == 1 ? "y" : "ies");
    } else {
        ESP_LOGW(TAG, "No /fpga directory yet (bitstream updates unimplemented)");
    }

    /* Left mounted: the future disk stack takes ownership from here. */
    return ESP_OK;
}
