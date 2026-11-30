/*
 * Q2e MCU firmware ("Copper") - Rev1 bench bring-up per PRD 2.2.3.5.
 *
 * Boot (SELFTEST 1): FPGA_DONE wait, then the unattended self-test
 * (selftest.c, Documents/Guides/SELFTEST.md) with the serial loader still running.
 * Otherwise: wait 500 ms for FPGA_DONE (2.2.3.5.1 step 1; RECONFIG_N pulses and
 * the FR6.4 recovery code on timeout), the FPGA ID test over JTAG (red
 * status on fail), the serial FPGA loader (SRAM or SOM flash, fpga_serial.c)
 * and the SPI link test. SD, RTC and Wi-Fi tests sit behind
 * OTHER_BOOT_TESTS. Then the //e's boot: hold the CPU, stage the ROMs, mount
 * the drives, release (Documents/Guides/BOOT_SEQUENCE.md 2.2).
 *
 * GPIO 40 (FPGA_DONE) is kept in its PRD-defined safe role: a strict INPUT
 * with the internal pull-down enabled, so the net has a defined level while
 * the SOM is unseated and nothing ever drives the DONE line from this side.
 */
#include <stdio.h>
#include <inttypes.h>
#include <stdbool.h>
#include <string.h>
#include <strings.h>
#include <dirent.h>
#include <unistd.h>
#include <sys/stat.h>
#include "esp_chip_info.h"
#include "esp_flash.h"
#include "esp_log.h"
#include "esp_system.h"
#include "driver/gpio.h"
#if CONFIG_SPIRAM
#include "esp_psram.h"
#endif
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "web_assets.h"
#include "boards_pins.h"
#include "status_led.h"
#include "sd_test.h"
#include "rtc_test.h"
#include "fpga_jtag.h"
#include "fpga_serial.h"
#include "selftest.h"
#include "esp_wifi.h"
#include "wifi_ntp.h"
#include "wifi_creds.h"
#include "usb_host.h"
#include "a2_web_input.h"
#include "a2_disk.h"
#include "ssc_modem.h"
#include "board_cfg.h"
#include "copper_defaults.h"
#include "a2_rom.h"

#include "copper_log.h"
#include "copper_defaults.h"

static const char *TAG = "copper_main";

/* PRD 2.2.3.5.1 step 1: if FPGA_DONE is not high after 500 ms, pulse
 * FPGA_RECONFIG_N twice, then enter recovery mode with the error LED. */
#define FPGA_DONE_TIMEOUT_MS 500
#define FPGA_DONE_POLL_MS    10
#define RECONFIG_PULSE_MS    10
#define RECONFIG_GAP_MS      50

/* Timezone for the RTC wall-clock: a saved board setting (board_cfg, NVS) that
 * defaults to COPPER_RTC_TZ_HOURS (copper_defaults.h). */
#define RTC_TZ_HOURS board_cfg_tz()

/* FPGA safe mode: every FPGA-facing pin stays high-Z and RECONFIG_N is never
 * pulsed, so a SOM flashed in the dock boots untouched. Set to 0 once the
 * SPI link / JTAG OTA code needs the pins. */
#define FPGA_SAFE_MODE 0

#ifndef SELFTEST
#define SELFTEST 0
#endif

#define OTHER_BOOT_TESTS 1

#define APPLE2E_MODE 1

/* JTAG SRAM load bench test: the first .fs file in /fpga/sram on the SD card
 * is loaded into the FPGA SRAM at boot, then moved to /fpga/sram/loaded/ so
 * it loads once (a failed load leaves it in place, to retry at the next
 * boot). Volatile: a power cycle brings back the flash image. (A .fs in
 * /fpga itself is the PRD 4.2.5 flash install, not this.) */
#if OTHER_BOOT_TESTS
#define SRAM_DIR "/sdcard/fpga/sram"
static void fpga_sram_load_from_sd(void)
{
    DIR *dir = opendir(SRAM_DIR);
    if (!dir) return;
    char name[256] = "";
    struct dirent *ent;
    while ((ent = readdir(dir))) {
        size_t n = strlen(ent->d_name);
        if (n > 3 && n < sizeof name && strcasecmp(ent->d_name + n - 3, ".fs") == 0) {
            strcpy(name, ent->d_name);
            break;
        }
    }
    closedir(dir);
    if (!name[0]) return;

    char path[300], done[300];
    snprintf(path, sizeof path, SRAM_DIR "/%s", name);
    esp_err_t ld = fpga_jtag_load_sram_fs(path);
    vTaskDelay(pdMS_TO_TICKS(100));
    ESP_LOGI(TAG, "JTAG SRAM load %s, FPGA_DONE=%d", ld == ESP_OK ? "OK" : "FAILED",
             gpio_get_level(PIN_FPGA_DONE));
    if (ld != ESP_OK) return;

    mkdir(SRAM_DIR "/loaded", 0777);             /* fails harmlessly if it exists */
    snprintf(done, sizeof done, SRAM_DIR "/loaded/%s", name);
    unlink(done);                                /* replace an older copy */
    if (rename(path, done) == 0) {
        ESP_LOGI(TAG, "moved %s to %s (copy it back to load it again)", path, done);
    } else {
        ESP_LOGW(TAG, "could not move %s: it loads again at the next boot", path);
    }
}
#endif

static bool wait_fpga_done(uint32_t timeout_ms)
{
    for (uint32_t waited = 0; waited < timeout_ms; waited += FPGA_DONE_POLL_MS) {
        if (gpio_get_level(PIN_FPGA_DONE)) {
            return true;
        }
        vTaskDelay(pdMS_TO_TICKS(FPGA_DONE_POLL_MS));
    }
    return gpio_get_level(PIN_FPGA_DONE);
}

/* PRD 2.2.3.5.1 step 1 failure handling: pulse RECONFIG_N twice (open-drain,
 * idles released high; low forces the FPGA to reconfigure). */
static void fpga_reconfig_pulse_twice(void)
{
    gpio_set_level(PIN_FPGA_RECONFIG_N, 0);
    vTaskDelay(pdMS_TO_TICKS(RECONFIG_PULSE_MS));
    gpio_set_level(PIN_FPGA_RECONFIG_N, 1);
    vTaskDelay(pdMS_TO_TICKS(RECONFIG_GAP_MS));
    gpio_set_level(PIN_FPGA_RECONFIG_N, 0);
    vTaskDelay(pdMS_TO_TICKS(RECONFIG_PULSE_MS));
    gpio_set_level(PIN_FPGA_RECONFIG_N, 1); /* released (open-drain high-Z) */
}

/* A gateware reload leaves the FPGA configured with the CPU held (bus_rst
 * clears sys_run) and the disk store empty: Copper owns the release now, and
 * it has no idea the bitstream changed.  Watch for a CPU that stays in reset
 * outside a boot -- that is the reload -- and put Copper through a clean boot
 * so it re-mounts A2CONFIG's images and releases the CPU as a cold start.
 *
 * A DONE edge is not a reliable trigger: an SRAM load does not always pulse
 * it, and acting on it interrupts a JTAG flash mid-session.  The held CPU is
 * what actually matters.  Without this, a JTAG load sits in reset until the
 * FPGA's 18.7 s failsafe and then boots with no disks.
 * Documents/Guides/BOOT_SEQUENCE.md. */
static volatile bool s_booting;   /* the boot path owns the hold */

/* One check, once the FPGA's telemetry is live: does the bitstream match this
 * firmware?  A mismatch used to present as a hardware fault ("it worked
 * yesterday"), because nothing on the wire said which image it was.  This only
 * reports: refusing to boot on a mismatch would have bricked the board. */
static void pairing_check(void)
{
    static bool done;
    a2_status_t st = {0};
    a2_get_status(&st);
    if (done || !st.tel_valid) return;
    done = true;

    const bool fw_developer = strcmp(FW_VARIANT, "developer") == 0;
    if (!st.proto_rev) {
        /* An image older than the pairing fields: it reports neither, so there is
         * nothing to compare.  Quiet by default; /api/status still shows proto 0. */
        ESP_LOGD(TAG, "FPGA image predates the pairing fields: not compared");
        return;
    }
    if (st.image_developer != fw_developer) {
        ESP_LOGE(TAG, "Image mismatch: the FPGA holds %s but this firmware is %s. "
                      "Pair q2e with the release firmware and q2e_developer with -developer "
                      "(PROGRAMMING.md 1.1).",
                 st.image_developer ? "q2e_developer" : "q2e",
                 fw_developer ? "the developer build" : "the release build");
    } else {
        ESP_LOGI(TAG, "FPGA/firmware pair OK: %s", st.image_developer ? "q2e_developer" : "q2e");
    }
}

static void fpga_reload_watch(void *arg)
{
    (void)arg;
    int held_ms = 0;
    for (;;) {
        vTaskDelay(pdMS_TO_TICKS(100));
        pairing_check();            /* one shot, once telemetry is live */
        a2_status_t st = {0};
        a2_get_status(&st);
        held_ms = st.resb ? 0 : held_ms + 100;
        /* tel_valid: with no telemetry (FPGA not configured, another image) resb
         * reads 0 by default, and restarting would loop under the serial loader.
         * a2_disk_saving: a restart re-mounts from the card, over unsaved writes. */
        if (st.tel_valid && !s_booting && !fpga_serial_busy() && !a2_update_busy() && !a2_rom_fatal() &&
            !a2_disk_saving() && held_ms >= 4000) {
            ESP_LOGW(TAG, "CPU held for %d ms and no boot in progress: restarting Copper "
                          "to re-mount and release it", held_ms);
            vTaskDelay(pdMS_TO_TICKS(300));
            esp_restart();
        }
    }
}

void app_main(void)
{
    ESP_LOGI(TAG, "Project Quercetin //e 20K (Q2e) MCU starting...");
    ESP_LOGI(TAG, "Build variant: %s", FW_VARIANT);

    esp_chip_info_t chip_info;
    uint32_t flash_size;
    esp_chip_info(&chip_info);

    ESP_LOGI(TAG, "Chip: ESP32-S3 with %d CPU core(s), WiFi%s%s, silicon revision v%d.%d",
             chip_info.cores,
             (chip_info.features & CHIP_FEATURE_BT) ? "/BT" : "",
             (chip_info.features & CHIP_FEATURE_BLE) ? "/BLE" : "",
             chip_info.revision / 100,
             chip_info.revision % 100);

    if (esp_flash_get_size(NULL, &flash_size) == ESP_OK) {
        ESP_LOGI(TAG, "Flash size: %" PRIu32 " MB (Quad SPI QIO)", flash_size / (1024 * 1024));
    }

#if CONFIG_SPIRAM
    size_t psram_size = esp_psram_get_size();
    ESP_LOGI(TAG, "PSRAM size: %zu KB", psram_size / 1024);
#else
    ESP_LOGI(TAG, "PSRAM: disabled in sdkconfig (the N16R8 module has 8 MB octal PSRAM)");
#endif
    ESP_LOGI(TAG, "Free heap: %" PRIu32 " bytes (internal: %" PRIu32 " bytes)",
             esp_get_free_heap_size(),
             esp_get_free_internal_heap_size());
    ESP_LOGI(TAG, "Embedded Web UI asset size: %zu bytes (gzipped)", web_index_html_gz_len);

    /* ---- Status NeoPixel (FR6.4): blue while the firmware starts ------ */
    ESP_ERROR_CHECK(status_led_init());
    status_led_set_state(LED_STATE_BOOT);
    status_led_start();

    /* ---- Board settings (NVS) -------------------------------------------
     * Before the console, the SPI task or the disk code can ask: the saved
     * HDMI video byte is loaded here and handed to a2_web_input's wanted
     * register, which the SPI task resends until the FPGA echoes it. */
    board_cfg_init();

    /* ---- Pin setup (PRD 13 pin map) ------------------------------------
     * GPIO 40 (FPGA_DONE): SAFE MODE - strict input with internal pull-down.
     * Never driven from this side; with the SOM unseated the pull-down gives
     * the net a defined low ("FPGA not configured"). Once the SOM is seated
     * the FPGA's DONE output simply overrules the ~45 kohm pull-down. */
    const gpio_config_t done_in = {
        .pin_bit_mask = 1ULL << PIN_FPGA_DONE,
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_ENABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&done_in));

#if FPGA_SAFE_MODE
    /* Safe mode: RECONFIG_N, SPI link, COPPER_IRQ and JTAG all plain inputs
     * with no pulls, so nothing on this side drives the SOM. */
    const gpio_config_t fpga_hiz = {
        .pin_bit_mask = (1ULL << PIN_FPGA_RECONFIG_N) |
                        (1ULL << PIN_SPI_SCK) | (1ULL << PIN_SPI_MISO) |
                        (1ULL << PIN_SPI_CS) | (1ULL << PIN_SPI_MOSI) |
                        (1ULL << PIN_COPPER_IRQ) |
                        (1ULL << PIN_FPGA_TCK) | (1ULL << PIN_FPGA_TMS) |
                        (1ULL << PIN_FPGA_TDI) | (1ULL << PIN_FPGA_TDO),
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&fpga_hiz));
    ESP_LOGW(TAG, "FPGA safe mode: all FPGA-facing pins high-Z, no RECONFIG_N pulse");
#else
    /* GPIO 41 (FPGA_RECONFIG_N): open-drain, released high (high-Z). */
    const gpio_config_t reconfig_od = {
        .pin_bit_mask = 1ULL << PIN_FPGA_RECONFIG_N,
        .mode = GPIO_MODE_OUTPUT_OD,
        .pull_up_en = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&reconfig_od));
    ESP_ERROR_CHECK(gpio_set_level(PIN_FPGA_RECONFIG_N, 1));
#endif

    /* CAPTURE: input with pull-up, button closes to GND (FR6.5). */
    const gpio_config_t buttons_in = {
        .pin_bit_mask = (1ULL << PIN_CAPTURE_BTN),
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_ENABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&buttons_in));

    /* Port 2 USB Host (J11) power switch (TPS2051C U17) & Fault monitor */
    const gpio_config_t host_pwr = {
        .pin_bit_mask = (1ULL << PIN_USB_HOST_EN),
        .mode = GPIO_MODE_INPUT_OUTPUT,
        .pull_up_en = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&host_pwr));
    usb_host_power_set(true); /* Enable 5V power to Port 2 USB Host */

    const gpio_config_t host_flt = {
        .pin_bit_mask = (1ULL << PIN_USB_HOST_FLT),
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_ENABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&host_flt));
    ESP_LOGI(TAG, "USB Host Port 2 (J11) 5V enabled (fault=%d)", usb_host_fault_get());

    /* ---- PRD 2.2.3.5.1 step 1: wait for FPGA configuration ------------ */
    status_led_set_state(LED_STATE_LOADING); /* amber slow blink: booting */
    ESP_LOGI(TAG, "Boot step 1: waiting %" PRIu32 " ms for FPGA_DONE (GPIO 40)",
             (uint32_t)FPGA_DONE_TIMEOUT_MS);
    if (wait_fpga_done(FPGA_DONE_TIMEOUT_MS)) {
        ESP_LOGI(TAG, "FPGA_DONE high: FPGA configured");
        /* Steps 2-5: the SPI link, ROM and disk re-mount all run before
         * a2_disk_init below, and the CPU release belongs to Copper now
         * (Q2E_CMD_SYS_RUN, Documents/Guides/BOOT_SEQUENCE.md). */
    } else {
        ESP_LOGW(TAG, "FPGA_DONE low after %d ms",
                 FPGA_DONE_TIMEOUT_MS);
#if FPGA_SAFE_MODE
        ESP_LOGW(TAG, "Safe mode: RECONFIG_N pulse skipped");
#else
        fpga_reconfig_pulse_twice();
#endif

        if (wait_fpga_done(1000)) {
            ESP_LOGI(TAG, "FPGA_DONE high after RECONFIG_N: FPGA configured");
        } else {
            /* Recovery mode, with the FR6.4 "FPGA not configured" code:
             * red, fast blink 4 Hz. Expected while the SOM is unseated. */
            ESP_LOGE(TAG, "FPGA still not configured: recovery mode (red 4 Hz)");
            status_led_set_state(LED_STATE_FPGA_ERR);
        }
    }

    /* ---- JTAG bring-up test: read the FPGA IDCODE through U9 (JP1 on ESP).
     * Read-only and leaves the pins high-Z, so it is fine in safe mode. */
#if !SELFTEST
    uint32_t idcode;
    bool jtag_ok = fpga_jtag_read_idcode(&idcode) == ESP_OK;
    if (jtag_ok) {
        ESP_LOGI(TAG, "TEST FPGA ID: PASS (JTAG IDCODE 0x%08" PRIX32 ", GW2A-18)", idcode);
    } else {
        /* Boot test: no FPGA ID is a fault, status LED red (steady). An
         * unconfigured FPGA (red 4 Hz) outranks it (FR6.4 priority). */
        ESP_LOGE(TAG, "TEST FPGA ID: FAIL (JTAG IDCODE 0x%08" PRIX32 ", want 0x%08X): "
                 "JP1 on 2-3? SOM seated? (PROGRAMMING.md 5.3)", idcode, FPGA_JTAG_IDCODE_GW2A18);
        if (status_led_get_state() != LED_STATE_FPGA_ERR) status_led_set_state(LED_STATE_FAULT);
    }
#endif

#if OTHER_BOOT_TESTS
    /* ---- microSD bring-up test (PRD 13: SDMMC 1-bit) -------------------
     * FR6.4: a failed SD card is a fault (red steady) - but an FPGA error
     * outranks it, so only promote to FAULT when the FPGA is fine. */
    ESP_LOGI(TAG, "SD card test");
    if (sd_test_run() != ESP_OK) {
        ESP_LOGE(TAG, "SD card test FAILED");
        if (gpio_get_level(PIN_FPGA_DONE)) {
            status_led_set_state(LED_STATE_FAULT);
        }
    } else {
        ESP_LOGI(TAG, "SD card test PASSED");
#if !SELFTEST
        if (jtag_ok) fpga_sram_load_from_sd();
#endif
    }
#endif

    /* FPGA SRAM load from the PC over this console (Documents/Guides/PROGRAMMING.md 5.5). */
    fpga_serial_start();

#if SELFTEST
    selftest_run();
#endif

#if APPLE2E_MODE
    /* The boot splash runs from here until a2_disk_boot(): CPU held in reset. */
    ESP_LOGI(TAG, "Starting Apple //e Console Keyboard bridge...");
    /* The Super Serial Card's modem first: the SPI task starts below and from
     * then on polls the card and asks this module for bytes. */
    ssc_modem_start();
    if (a2_web_input_start() != ESP_OK) {
        /* Without this task the //e has no keyboard, no disks and no telemetry. */
        ESP_LOGE(TAG, "SPI/input task did not start: keyboard and disks are dead");
        status_led_set_state(LED_STATE_FAULT);
    }
    /* Dynamic ROM staging: stage modular system and character ROMs into FPGA */
    if (gpio_get_level(PIN_FPGA_DONE)) {
        /* Hold first: after a Copper restart the //e is still running from the
         * ROMs about to be rewritten, and after a reconfiguration this turns
         * off the FPGA's 18.7 s failsafe, which would release into blank ROMs. */
        a2_sys_hold();
        a2_rom_stage_boot();
    } else {
        ESP_LOGW(TAG, "FPGA_DONE low: skipping ROM staging");
    }
#endif

#if OTHER_BOOT_TESTS
    /* ---- Wi-Fi + NTP, then program the RTC from network time -----------
     * FR6.4: cyan (breathing) while joining in station mode, then back to
     * the prior state. Bring-up credentials in .env; production
     * stores them in NVS provisioned from the OSD/web portal.
     * The task runs alongside the disk mount; the CPU starts at the join,
     * and NTP finishes behind it. */
    status_led_state_t led_before_wifi = status_led_get_state();
    status_led_set_state(LED_STATE_WIFI_JOINING);
    wifi_ntp_start();
#endif

#if APPLE2E_MODE
    if (q2e_usb_host_start() != ESP_OK) ESP_LOGW(TAG, "USB HID Host failed to start");
    s_booting = true;              /* the boot path owns the CPU hold */
    a2_disk_init();
    /* Without the splash, nothing on the screen is waiting for the network. */
    bool splash = a2_disk_splash_on();
    if (!splash) a2_disk_boot();
#endif

#if OTHER_BOOT_TESTS
    /* ---- RTC bring-up test (PRD 3.3: DS3231MZ on I2C) ------------------
     * Same FR6.4 priority rule as the SD test: only promote to FAULT when
     * the FPGA is fine (FPGA errors outrank faults). */
    ESP_LOGI(TAG, "RTC test");
    if (rtc_test_run() != ESP_OK) {
        ESP_LOGE(TAG, "RTC test FAILED");
        if (gpio_get_level(PIN_FPGA_DONE)) {
            led_before_wifi = LED_STATE_FAULT;
        }
    } else {
        ESP_LOGI(TAG, "RTC test PASSED");
    }

    esp_err_t join_err = wifi_ntp_wait_join();
#if APPLE2E_MODE
    if (splash) {
        char note[40];
        if (join_err != ESP_OK) {
            wifi_ntp_join_why(note, sizeof note);
            a2_disk_splash_wifi(false);
            a2_disk_splash_note(1, note);
            a2_disk_splash_ap(COPPER_AP_SSID, wifi_ntp_ap_pass(), COPPER_AP_IP);
        }
        /* Capped so a slow time server cannot stall the boot; sync carries on behind. */
        const bool synced = join_err == ESP_OK && wifi_ntp_wait_sync(3000);
        /* The clock the //e will read, and where it came from: network time is
         * written to the DS3231 first, so a wrong date in ProDOS is the
         * software's, not the clock's. */
        if (synced) rtc_program_from_system_time(RTC_TZ_HOURS);
        char dt[24];
        bool osf = false;
        if (rtc_get_info(dt, sizeof dt, NULL, &osf) != ESP_OK) snprintf(note, sizeof note, "No clock chip");
        else if (osf && !synced)                            snprintf(note, sizeof note, "Clock not set");
        else snprintf(note, sizeof note, "%.16s %s", dt, synced ? "NTP" : "RTC");   /* to the minute */
        a2_disk_splash_note(2, note);
        a2_disk_splash_ntp(synced);
    }
#endif
    status_led_set_state(led_before_wifi);
#endif

#if APPLE2E_MODE
    if (a2_web_server_start() != ESP_OK) ESP_LOGE(TAG, "Web UI and REST API are unavailable");
    if (splash) a2_disk_boot();
    s_booting = false;
    if (led_before_wifi != LED_STATE_FAULT && led_before_wifi != LED_STATE_FPGA_ERR) {
        status_led_set_state(LED_STATE_READY);
    }
    /* Boot sequence owner: app_main hands the CPU release to Copper
     * (a2_disk_init/a2_disk_boot), and this watcher restarts Copper when the
     * gateware is reloaded out from under it.  Started here, not after the
     * Wi-Fi wait below (up to 120 s). */
#if !FPGA_SAFE_MODE
    xTaskCreate(fpga_reload_watch, "fpga_watch", 3072, NULL, 2, NULL);
#endif
#endif

#if OTHER_BOOT_TESTS
    bool ntp_ok = false;
    esp_err_t wifi_err = wifi_ntp_wait_done(&ntp_ok);
    bool rtc_from_ntp = false;
    if (wifi_err != ESP_OK) {
        ESP_LOGE(TAG, "Wi-Fi join failed (%s): RTC keeps its previous time",
                 esp_err_to_name(wifi_err));
    } else if (!ntp_ok) {
        ESP_LOGW(TAG, "NTP sync incomplete: RTC keeps its previous time");
    } else {
        ESP_LOGI(TAG, "NTP time acquired, programming RTC (UTC%+d)", RTC_TZ_HOURS);
        if (rtc_program_from_system_time(RTC_TZ_HOURS) == ESP_OK) {
            ESP_LOGI(TAG, "RTC programmed from network time");
            rtc_from_ntp = true;
        } else {
            ESP_LOGE(TAG, "RTC programming failed");
        }
    }
#ifdef Q2E_RADIO_OFF
    /* Bench diagnostic: radio off after the NTP join, to test its effect on power. */
    ESP_LOGW(TAG, "Radio off (Q2E_RADIO_OFF): esp_wifi_stop = %s", esp_err_to_name(esp_wifi_stop()));
#endif
#endif

    while (1) {
        vTaskDelay(pdMS_TO_TICKS(10000));
        /* A sync that lands after the boot window still has to reach the RTC:
         * without this the //e clock (and every capture filename) stayed wrong
         * until someone pressed "sync" by hand. */
        if (!rtc_from_ntp && wifi_ntp_is_synced()) {
            if (rtc_program_from_system_time(RTC_TZ_HOURS) == ESP_OK) {
                ESP_LOGI(TAG, "RTC programmed from a late NTP sync (UTC%+d)", RTC_TZ_HOURS);
                rtc_from_ntp = true;
            }
        }
        ESP_LOGI(TAG, "heartbeat: led_state=%d fpga_done=%d heap_free=%" PRIu32,
                 (int)status_led_get_state(), gpio_get_level(PIN_FPGA_DONE),
                 esp_get_free_heap_size());
    }
}
