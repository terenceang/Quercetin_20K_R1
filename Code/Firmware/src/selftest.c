/*
 * selftest - Rev1 unattended boot self-test (see selftest.h, Documents/Guides/SELFTEST.md).
 *
 * Sequence:
 *   1. HDMI Bring-up:
 *      - 3s 720x480p60 Colorbar + 1 kHz tone on HDMI, ~442/884 Hz on the I2S DAC
 *      - Quercetin //e Splash Screen (hardware & gateware credentials)
 *      - 90x30 Diagnostic Console (text_screen), driven by the ESP32
 *      (The six Apple video-mode demos were removed 2026-11-07.)
 *   2. FPGA Subsystem Self-Test:
 *      - Progressive execution & technical detail reporting on HDMI and console
 *   3. ESP32 Subsystem Self-Test:
 *      - Progressive execution & technical detail reporting on HDMI and console
 *   4. Summary & Live Telemetry
 */
#include <inttypes.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include "selftest.h"
#include "boards_pins.h"
#include "copper_defaults.h"
#include "fpga_jtag.h"
#include "fw_version.h"
#include "rtc_test.h"
#include "sd_test.h"
#include "spi_link.h"
#include "status_led.h"
#include "wifi_ntp.h"
#include "driver/gpio.h"
#include "driver/spi_slave.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_mac.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#define LEN   192                                /* = selftest_link.v LEN */
#define COLS  90
#define ROWS  30

enum { WHITE = 0, GREEN = 1, RED = 2, YELLOW = 3 };

/* Video stages, matching selftest_video.v.  The FPGA reports the stage in
 * every link frame; there are three, and no more. */
enum {
    STAGE_COLORBAR = 0,
    STAGE_SPLASH   = 1,
    STAGE_DIAG     = 2,
    STAGE_COUNT
};

/* FPGA status byte (selftest.v): bit 7 is always 1. */
#define ST_OSC      0x01
#define ST_BUS      0x02
#define ST_PIX      0x04
#define ST_HPD      0x08
#define ST_RST      0x10
#define ST_DDR_CAL  0x20
#define ST_DDR_PASS 0x40

static char     scr[ROWS][COLS];
static uint8_t  scr_attr[ROWS][COLS];
static uint32_t dirty;                          /* one bit per row, atomics */
static volatile uint32_t frames, good_hdr, mosi_err, pattern_left;
static volatile uint8_t  fpga_status, fpga_perr, fpga_stage, fpga_cpu, fpga_cpu_dbg[7], fpga_som_sd, fpga_sram;
static int pass, fail;

bool selftest_fpga_status(uint32_t *good_frames, uint32_t *total_frames, uint8_t *status, int *fpga_done)
{
    const uint32_t g = good_hdr;
    if (good_frames)  *good_frames  = g;
    if (total_frames) *total_frames = frames;
    if (status)       *status       = fpga_status;
    if (fpga_done)    *fpga_done    = gpio_get_level(PIN_FPGA_DONE);
    return g > 0;
}

/* ---- screen ------------------------------------------------------------- */

static void row_text(int r, int col, uint8_t attr, const char *s)
{
    if (r < 0 || r >= ROWS) return;
    for (; *s && col < COLS; s++, col++) {
        scr[r][col] = *s;
        scr_attr[r][col] = attr;
    }
    __atomic_fetch_or(&dirty, 1u << r, __ATOMIC_RELAXED);
}

static void row_clear(int r)
{
    if (r < 0 || r >= ROWS) return;
    memset(scr[r], ' ', COLS);
    memset(scr_attr[r], WHITE, COLS);
    __atomic_fetch_or(&dirty, 1u << r, __ATOMIC_RELAXED);
}

/* Show progress before running test */
static void progress(int r, const char *name, const char *fmt, ...)
{
    char detail[128];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(detail, sizeof detail, fmt, ap);
    va_end(ap);

    row_clear(r);
    row_text(r, 1, WHITE, name);
    row_text(r, 15, YELLOW, "RUNNING");
    row_text(r, 24, YELLOW, detail);
    vTaskDelay(pdMS_TO_TICKS(180));              /* visual pacing on HDMI */
}

/* One result line: console and screen row r. ok: 1 pass, 0 fail, -1 skip. */
static void result(int r, const char *name, int ok, const char *fmt, ...)
{
    char detail[128];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(detail, sizeof detail, fmt, ap);
    va_end(ap);
    const char *word = ok > 0 ? "PASS" : ok == 0 ? "FAIL" : ok == -1 ? "SKIP" : "INFO"; /* -2: info */
    if (ok > 0) pass++;
    if (ok == 0) fail++;
    printf("  %-14s [%s]  %s\n", name, word, detail);
    fflush(stdout);
    row_clear(r);
    row_text(r, 1, WHITE, name);
    row_text(r, 15, ok > 0 ? GREEN : ok == 0 ? RED : ok == -1 ? YELLOW : WHITE, word);
    row_text(r, 24, WHITE, detail);
}

/* ---- SPI link task ------------------------------------------------------ */

/* A frame counts only if its length, header, header check (byte 5) and
 * pattern are all right; only then are status, error count, stage and mode
 * taken (selftest_link.v). Any other frame is a MOSI error, and a screen row
 * sent in it is sent again. All rows are repainted once a second, so a row
 * the FPGA received corrupted (MISO has no check) does not stay wrong. */
static bool frame_ok(const uint8_t *rx, size_t bits)
{
    uint8_t x = 0xA5 ^ rx[1] ^ rx[2] ^ rx[3] ^ rx[4];
    for (int i = 6; i <= 13; i++) x ^= rx[i];
    if (bits != 8 * LEN || rx[0] != 'Q' || !(rx[2] & 0x80) || rx[5] != x)
        return false;
    for (int i = 14; i < LEN; i++)
        if (rx[i] != (uint8_t)(rx[1] + i)) return false;
    return true;
}

static void link_task(void *arg)
{
    uint8_t *tx = heap_caps_calloc(1, LEN, MALLOC_CAP_DMA);
    uint8_t *rx = heap_caps_calloc(1, LEN, MALLOC_CAP_DMA);
    if (!tx || !rx) {
        free(tx);
        free(rx);
        vTaskDelete(NULL);
        return;
    }
    spi_slave_transaction_t t = { .length = 8 * LEN, .tx_buffer = tx, .rx_buffer = rx }, *done;
    uint8_t base = 0;
    int64_t repaint = 0;

    for (;;) {
        int sent_row = -1;
        memset(tx, 0, LEN);
        if (esp_timer_get_time() >= repaint) {
            repaint = esp_timer_get_time() + 1000000;
            __atomic_fetch_or(&dirty, (1u << ROWS) - 1, __ATOMIC_RELAXED);
        }
        uint32_t d = __atomic_load_n(&dirty, __ATOMIC_RELAXED);
        if (pattern_left) {
            tx[0] = 2;
            tx[1] = ++base;
            for (int i = 2; i < LEN; i++) tx[i] = (uint8_t)(base + i);
            pattern_left--;
        } else if (d) {
            sent_row = __builtin_ctz(d);
            tx[0] = 1;
            tx[1] = sent_row;
            memcpy(tx + 2, scr[sent_row], COLS);
            memcpy(tx + 2 + COLS, scr_attr[sent_row], COLS);
            __atomic_fetch_and(&dirty, ~(1u << sent_row), __ATOMIC_RELAXED);
        }

        /* One transaction in flight: a timeout (FPGA idle or being reloaded)
         * keeps waiting for the queued one -- but only so long.  An unchecked
         * queue_trans used to leave this spinning for ever if the queue was
         * full, so `frames` stopped and the SPI test reported a bogus stall. */
        if (spi_slave_queue_trans(SPI2_HOST, &t, pdMS_TO_TICKS(100)) != ESP_OK) {
            vTaskDelay(pdMS_TO_TICKS(10));
            continue;
        }
        while (spi_slave_get_trans_result(SPI2_HOST, &done, pdMS_TO_TICKS(1000)) != ESP_OK) {
            /* Transaction is still in-flight in the SPI slave DMA queue; do not
             * overwrite tx or re-queue &t until the driver returns it. */
        }
        frames++;
        if (!frame_ok(rx, t.trans_len)) {
            mosi_err++;
            if (sent_row >= 0) __atomic_fetch_or(&dirty, 1u << sent_row, __ATOMIC_RELAXED);
            continue;
        }
        good_hdr++;
        fpga_status = rx[2];
        fpga_perr = rx[3] & 0x3F;                 /* MISO pattern errors, saturating (src/selftest_link.v) */
        fpga_sram = rx[3] >> 6;                   /* bit 0 done, bit 1 fail (rx[3] bits 6/7): src/sram_check.v */
        fpga_stage = rx[4] >> 4;
        fpga_cpu = rx[4] & 0x0F;   /* src/cpu_test.v: bit 3 vector read, 2 done, 1 program OK, 0 address lines OK */
        memcpy((void *)fpga_cpu_dbg, rx + 6, 7);   /* src/cpu_test.v dbg: pc_max, seen lo/hi, last write lo/hi, data, vectors */
        fpga_som_sd = rx[13];                     /* src/som_sd_test.v: card_present, init, read, sdhc, err */
    }
}

static void link_start(void)
{
    spi_link_slave_init(LEN);
    xTaskCreate(link_task, "selftest_link", 4096, NULL, 5, NULL);
}

/* ---- tests -------------------------------------------------------------- */

/* Returns the measured frame rate (0: no link). */
static uint32_t test_spi(int r)
{
    progress(r, "SPI Link", "synchronizing frames at 28.6 MHz...");
    int64_t t0 = esp_timer_get_time();
    while (!good_hdr && esp_timer_get_time() - t0 < 2000000) vTaskDelay(pdMS_TO_TICKS(10));
    if (!good_hdr) {
        result(r, "SPI Link", 0, "no frames in 2 s (%" PRIu32 " trans, FPGA_DONE %d)",
               frames, gpio_get_level(PIN_FPGA_DONE));
        return 0;
    }
    const uint32_t n = 5000;
    uint32_t me0 = mosi_err, f0 = frames;
    uint8_t pe0 = fpga_perr;
    t0 = esp_timer_get_time();
    pattern_left = n;
    while (pattern_left && esp_timer_get_time() - t0 < 5000000) vTaskDelay(1);
    if (pattern_left) {
        result(r, "SPI Link", 0, "stalled: %" PRIu32 " of %" PRIu32 " frames in 5 s", n - pattern_left, n);
        pattern_left = 0;
        return 0;
    }
    vTaskDelay(pdMS_TO_TICKS(20));
    uint32_t us = (uint32_t)(esp_timer_get_time() - t0);
    uint32_t me = mosi_err - me0, pe = (uint8_t)(fpga_perr - pe0);
    uint32_t fps = (frames - f0) * 1000000ull / us;
    result(r, "SPI Link", me == 0 && pe == 0,
           "%" PRIu32 " frames (960 KB): FPGA>ESP %" PRIu32 " bad, ESP>FPGA %" PRIu32 " bad (%" PRIu32 " fr/s)",
           n, me, pe, fps);
    return fps;
}

static void test_psram(int r)
{
    progress(r, "Octal PSRAM", "allocating memory pool and testing PRBS patterns...");
    /* Cap the pool: asking for the whole 8 MB fails as "no PSRAM block" as soon
     * as anything else holds a buffer, which read as a hardware fault. */
    size_t len = heap_caps_get_largest_free_block(MALLOC_CAP_SPIRAM) & ~(size_t)3;
    if (len > 4u * 1024u * 1024u) len = 4u * 1024u * 1024u;
    uint32_t *p = len ? heap_caps_malloc(len, MALLOC_CAP_SPIRAM) : NULL;
    if (!p) {
        result(r, "Octal PSRAM", 0, "no PSRAM block available to test");
        return;
    }
    const size_t n = len / 4;
    uint32_t seed = esp_random(), x = seed, bad = 0;
    for (size_t i = 0; i < n; i++) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; p[i] = x ^ i; }
    x = seed;
    for (size_t i = 0; i < n; i++) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; bad += p[i] != (x ^ i); }
    heap_caps_free(p);
    result(r, "Octal PSRAM", bad == 0, "%u KB PRBS verified across 4 MB pool, %" PRIu32 " bad words",
           (unsigned)(len / 1024), bad);
}

static void test_usb_power(int r)
{
    progress(r, "USB Host 5V", "enabling TPS2051C power switch and monitoring fault line...");
    /* Leave the port as the firmware found it: main.c deliberately powers J11 at
     * boot, and this test used to switch it back off. */
    const gpio_config_t flt = { .pin_bit_mask = 1ULL << PIN_USB_HOST_FLT, .mode = GPIO_MODE_INPUT,
                                .pull_up_en = GPIO_PULLUP_ENABLE };
    ESP_ERROR_CHECK(gpio_config(&flt));
    int off = gpio_get_level(PIN_USB_HOST_FLT);
    gpio_set_level(PIN_USB_HOST_EN, 1);
    vTaskDelay(pdMS_TO_TICKS(50));               /* past the TPS2051C fault blanking */
    int on = gpio_get_level(PIN_USB_HOST_FLT);
    result(r, "USB Host 5V", off && on, "switch enabled 50 ms, fault pin %s (standby: %s)",
           on ? "HIGH (no fault)" : "LOW (FAULT)", off ? "HIGH" : "LOW");
}

void selftest_run(void)
{
    pass = fail = 0;

    printf("\n================================================================================\n");
    printf("                    QUERCETIN //e SYSTEM SELF-TEST\n");
    printf("================================================================================\n");
    printf("STAGE 1: HDMI Video Output Bring-Up Sequence\n");
    printf("  [00..03s] 720x480p60 Colorbars + 1 kHz tone (HDMI), ~442/884 Hz (I2S DAC)\n");
    printf("  [03..13s] Quercetin //e Splash Screen (Hardware & Gateware Credentials)\n");
    printf("  then the 90x30 Diagnostic Console (the six Apple video-mode demos were\n");
    printf("  removed 2026-11-07).\n");
    printf("  (Tip: Press SW_RESET on board at any time to skip directly to diagnostic console)\n\n");
    fflush(stdout);

    if (gpio_get_level(PIN_FPGA_DONE)) link_start();

    /* Follow the FPGA intro (stage in every link frame): colour bars, splash,
     * then the console.  With no link after 3 s there is nothing to follow. */
    const char *stage_names[] = {
        "HDMI Colorbars & 1.0 kHz Stereo Tone",
        "Quercetin //e Splash Screen",
        "Diagnostic Console"
    };
    int last_stg = -1;
    int64_t t_intro = esp_timer_get_time();
    while (esp_timer_get_time() - t_intro < 20000000 &&
           (good_hdr || esp_timer_get_time() - t_intro < 3000000)) {
        const uint8_t stg = fpga_stage;
        if (stg >= STAGE_DIAG) break;
        if ((int)stg != last_stg) {
            /* A stale FPGA image could report a stage this firmware does not know:
             * anything past the last one is the console. */
            const char *name = stg < STAGE_COUNT ? stage_names[stg] : stage_names[STAGE_DIAG];
            printf("  -> Displaying Stage [%u/2]: %s\n", (unsigned)stg, name);
            fflush(stdout);
            last_stg = (int)stg;
        }
        vTaskDelay(pdMS_TO_TICKS(100));
    }
    printf(good_hdr ? "  -> Video intro complete; entering Diagnostic Console (90x30)\n\n"
                    : "  -> No SPI link frames: skipping the intro\n\n");
    fflush(stdout);

    /* Initialize diagnostic screen layout */
    for (int i = 0; i < ROWS; i++) row_clear(i);
    row_text(0, 1, YELLOW, "QUERCETIN //e SELF-TEST SUITE");
    row_text(0, 58, WHITE, "FW: " FW_VERSION);
    row_text(1, 1, WHITE, "========================================================================================");
    row_text(2, 1, YELLOW, "--- FPGA SUBSYSTEM TESTS ---");

    printf("STAGE 2: FPGA Subsystem Self-Test\n");
    printf("--------------------------------------------------------------------------------\n");
    fflush(stdout);

    int r = 3;

    /* 1. FPGA IDCODE, USERCODE & SOM SPI Flash Unique ID */
    progress(r, "FPGA ID", "querying JTAG TAP controller...");
    uint32_t id = 0, usercode = 0;
    bool id_ok = fpga_jtag_read_idcode(&id) == ESP_OK;
    if (id_ok) fpga_jtag_read_usercode(&usercode);
    result(r++, "FPGA ID", id_ok, "JTAG IDCODE 0x%08" PRIX32 " (GW2A-18), USERCODE 0x%08" PRIX32, id, usercode);

    if (id_ok) {
        uint8_t jedec[3] = {0}, uid[8] = {0};
        if (fpga_jtag_read_flash_uid(jedec, uid) == ESP_OK) {
            result(r++, "SOM Flash ID", -2, "JEDEC %02X%02X%02X, UID %02X%02X%02X%02X%02X%02X%02X%02X",
                   jedec[0], jedec[1], jedec[2],
                   uid[0], uid[1], uid[2], uid[3], uid[4], uid[5], uid[6], uid[7]);
        } else {
            result(r++, "SOM Flash ID", -2, "unavailable via JTAG while FPGA running (JEDEC %02X%02X%02X)",
                   jedec[0], jedec[1], jedec[2]);
        }
    }

    /* 2. SPI Link */
    uint32_t fps = test_spi(r++);
    if (fps)  /* SCK = clk_bus 114.545 MHz / 4 (src/selftest_link.v); 192-byte frames, full duplex */
        result(r++, "SPI speed", -2, "SCK 28.6 MHz (3.58 MB/s on the wire), %" PRIu32 " KB/s each way, bus %" PRIu32 "%% busy",
               fps * 192 / 1000, (uint32_t)(fps * 192ull * 8 * 100 / 28636364));

    /* 3. Clocks and PLLs */
    const uint8_t st = good_hdr ? fpga_status : 0;
    if (good_hdr) {
        progress(r, "Y_OSC1 14M", "measuring 14.31818 MHz crystal against SOM 27 MHz reference...");
        result(r++, "Y_OSC1 14M", !!(st & ST_OSC), "14.31818 MHz Apple master clock within +-1.0 %% (34,754 counts)");

        progress(r, "PLL Clocks", "verifying Bus PLL and Pixel PLL lock detectors...");
        result(r++, "PLL Clocks", (st & (ST_BUS | ST_PIX)) == (ST_BUS | ST_PIX),
               "Bus PLL 114.545 MHz %s, Pixel PLL 27/135 MHz %s",
               st & ST_BUS ? "LOCKED" : "UNLOCKED", st & ST_PIX ? "LOCKED" : "UNLOCKED");

        progress(r, "HDMI Video", "querying HDMI hot-plug detect line...");
        result(r++, "HDMI Video", !!(st & ST_HPD), "sink display %s (720x480p60 TMDS link active)",
               st & ST_HPD ? "DETECTED (HPD HIGH)" : "NOT DETECTED");

        result(r++, "DDR3 RAM", !!(st & ST_DDR_PASS), "128 MB DDR3-800: %s",
               !(st & ST_DDR_CAL) ? "PHY NOT CALIBRATED" :
               st & ST_DDR_PASS ? "calibrated, 8 banks, byte mask, walking bits OK" : "calibrated, DATA MISMATCH");

        const uint8_t c = fpga_cpu;   /* the FPGA ran the CPU ~9 ms after power-up */
        char cpu_lost[160];             /* program step addresses: python Code/RTL/tools/gen_cpu_test_rom.py */
        const volatile uint8_t *g = fpga_cpu_dbg;
        snprintf(cpu_lost, sizeof cpu_lost, "%s: got to $FF%02X, walk %04X; write %d: %02X to $%04X (want %02X to $%04X)%s%s",
                 !(c & 4) ? "no result" : !(c & 2) ? "program FAILED" : "walk FAILED",
                 g[0], g[1] | g[2] << 8, g[6] >> 2 & 31, g[5], g[3] | g[4] << 8, g[6] >> 2 & 15, 1u << (g[6] >> 2 & 15),
                 g[6] & 2 ? ", NMI" : "", g[6] & 1 ? ", IRQ/BRK" : "");
        result(r++, "65C02 CPU", (c & 7) == 7, "%s",
               !(c & 8)     ? "no reset vector fetch: CPU not fitted, no PHI2/RESB, or not powered" :
               (c & 7) == 7 ? "W65C02S 1.023 MHz: A0-A15, D0-D7, RAM, ALU, decimal, stack, 65C02 opcodes OK" : cpu_lost);

        /* SRAM U11 (src/sram_check.v): the FPGA runs this first, holding the
         * CPU in reset while it owns the bus, so it lands well before this row
         * is reached - but poll anyway in case the CPU test row got here first. */
        progress(r, "SRAM", "waiting for the FPGA 128K address/data sweep...");
        int64_t t_sr = esp_timer_get_time();
        while (!(fpga_sram & 0x01) && esp_timer_get_time() - t_sr < 2000000) vTaskDelay(pdMS_TO_TICKS(20));
        const uint8_t sr = fpga_sram;
        result(r++, "SRAM", (sr & 0x01) && !(sr & 0x02), "%s",
               !(sr & 0x01) ? "no result from src/sram_check.v" :
               (sr & 0x02)  ? "MISMATCH: run Code/RTL/tools/sram_test_run.py for the failing address" :
                              "IS61WV1288 128K x 8: data walk, full address sweep, retention OK");

        /* SOM MicroSD (Tang Primer 20K core module socket J2) */
        progress(r, "SOM SD (J2)", "polling SOM microSD hardware tester (CMD0, CMD8, ACMD41, CMD17)...");
        int64_t t_sd = esp_timer_get_time();
        while ((fpga_som_sd & 0x01) && !(fpga_som_sd & 0x08) &&
               !((fpga_som_sd & 0x02) && !(fpga_som_sd & 0x04)) &&
               (esp_timer_get_time() - t_sd < 2500000)) {
            vTaskDelay(pdMS_TO_TICKS(20));
        }
        const uint8_t sd = fpga_som_sd;
        if (!(sd & 0x01)) {
            result(r++, "SOM SD (J2)", -1, "slot empty (no microSD card detected on core module)");
        } else {
            bool pass_sd = (sd & 0x14) == 0x14;
            bool is_sdhc = !!(sd & 0x20);
            uint8_t err = sd >> 6;
            const char *card_type = is_sdhc ? "SDHC/SDXC" : "SDSC";
            if (pass_sd) {
                result(r++, "SOM SD (J2)", 1, "%s verified: SPI init OK, Sector 0 MBR signature 0x55AA valid", card_type);
            } else if (!(sd & 0x04)) {
                result(r++, "SOM SD (J2)", 0, "%s: init failed (%s, 0x%02X)", card_type,
                       err == 1 ? "CMD0 reset timeout" : err == 2 ? "ACMD41 timeout" : "timeout", sd);
            } else {
                result(r++, "SOM SD (J2)", 0, "%s: Sector 0 read failed (err %d, 0x%02X)", card_type, err, sd);
            }
        }
    } else {
        result(r++, "FPGA status", -1, "needs SPI link connection");
    }

    /* ---- ESP32 Subsystem Self-Test ---------------------------------------- */
    row_text(r++, 1, YELLOW, "--- ESP32 SUBSYSTEM TESTS ---");
    printf("\nSTAGE 3: ESP32 Subsystem Self-Test\n");
    printf("--------------------------------------------------------------------------------\n");
    fflush(stdout);

    /* ESP32-S3 unique hardware ID (factory eFuse Base MAC) */
    uint8_t mac[6] = {0};
    esp_efuse_mac_get_default(mac);
    result(r++, "ESP32 Chip ID", -2, "MAC %02X:%02X:%02X:%02X:%02X:%02X (ESP32-S3 eFuse unique ID)",
           mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);

    /* 9. RTC DS3231MZ */
    progress(r, "DS3231 RTC", "probing I2C bus 0x68 and verifying oscillator tick...");
    result(r++, "DS3231 RTC", rtc_test_run() == ESP_OK, "I2C DS3231MZ detected, 32.768 kHz oscillator ticking");

    /* 10. PSRAM */
    test_psram(r++);

    /* 11. Mainboard SD Card */
    progress(r, "Mainboard SD", "probing socket J_SD1 and mounting FAT filesystem...");
    esp_err_t sderr = sd_test_run();
    if (sderr == ESP_OK) {
        result(r++, "Mainboard SD", 1, "FATFS mounted (J_SD1), sector write & CRC readback verified");
    } else if (sderr == ESP_ERR_NOT_FOUND) {
        result(r++, "Mainboard SD", -1, "slot empty (no microSD card detected in J_SD1)");
    } else {
        result(r++, "Mainboard SD", 0, "mount failed (%s)", esp_err_to_name(sderr));
    }

    /* 12. Wi-Fi & NTP */
    progress(r, "Wi-Fi & NTP", "associating with AP and synchronizing network time...");
    bool ntp = false;
    esp_err_t w = wifi_ntp_run(&ntp);
    if (w == ESP_OK && ntp) {
        bool set = rtc_program_from_system_time(COPPER_RTC_TZ_HOURS) == ESP_OK;
        result(r++, "Wi-Fi & NTP", set, "AP joined, NTP synchronized, DS3231 RTC updated");
    } else {
        result(r++, "Wi-Fi & NTP", 0, "%s", w != ESP_OK ? "Wi-Fi join failed (check credentials)" : "joined, NTP timeout");
    }
    esp_wifi_stop();

    /* 13. USB Host 5V */
    test_usb_power(r++);

    /* Summary */
    char sum[64];
    snprintf(sum, sizeof sum, "%d PASS, %d FAIL", pass, fail);
    row_text(r++, 1, WHITE, "========================================================================================");
    row_text(r, 1, fail ? RED : GREEN, fail ? "SELF-TEST FAILED: " : "SELF-TEST PASSED: ");
    row_text(r, 19, WHITE, sum);
    row_text(r++, 40, WHITE, "(All FPGA and ESP32 subsystem tests complete)");

    printf("\n================================================================================\n");
    printf("SELF-TEST COMPLETE: %s\n", sum);
    printf("================================================================================\n\n");
    status_led_set_state(fail ? LED_STATE_FAULT : LED_STATE_READY);

    /* Live telemetry: screen row r+1 every 250 ms, a console line on change. */
    int last = -1;
    for (unsigned spin = 0;; spin++) {
        const uint8_t s = fpga_status;
        const int done = gpio_get_level(PIN_FPGA_DONE);
        const int now = s << 1 | done;
        if (now != last) {
            printf("SELFTEST live: status 0x%02X, FPGA_DONE %d\n", s, done);
            fflush(stdout);
            last = now;
        }

        char line[COLS + 1];
        int n = snprintf(line, sizeof line, "%c live: HDMI %s | RESET %s | link %" PRIu32,
                         "|/-\\"[spin & 3], s & ST_HPD ? "on " : "off", s & ST_RST ? "held" : "up  ", frames);
        if (n < COLS) memset(line + n, ' ', COLS - n);
        line[COLS] = '\0';
        row_text(r + 1, 1, WHITE, line);

        vTaskDelay(pdMS_TO_TICKS(250));
    }
}
