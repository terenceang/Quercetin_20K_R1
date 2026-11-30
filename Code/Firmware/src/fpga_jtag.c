/*
 * fpga_jtag - bit-banged JTAG to the GW2A through U9 (see fpga_jtag.h):
 * IDCODE read, SRAM load and SOM config-flash write, following the Gowin
 * sequences (UG290, TN653) as implemented in openFPGALoader src/gowin.cpp.
 * TDO changes on the falling TCK edge and is sampled before the rising one.
 * Control clocks run at ~250 kHz; bulk data uses clk_fast (register writes).
 */
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fpga_jtag.h"
#include "boards_pins.h"
#include "driver/gpio.h"
#include "esp_rom_sys.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "soc/gpio_reg.h"
#include "esp_private/esp_gpio_reserve.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/semphr.h"
#include "esp_heap_caps.h"

#define HALF_US 2

/* Bitstream data clock: direct GPIO register writes, TMS held low. FAST_NOPS
 * pads each TCK half period.  It was tuned at 240 MHz (~4 ns per nop); the
 * rate is checked at boot instead of assumed, because a slower CPU silently
 * stretches every half period and only shows up as a CRC_ERR during a load. */
#define FAST_NOPS 8
#define JTAG_TUNED_MHZ 240
_Static_assert(PIN_FPGA_TDI < 32 && PIN_FPGA_TDO < 32 && PIN_FPGA_TCK >= 32, "clk_fast assumes TDI/TDO in bank 0, TCK in bank 1");

static inline void nops(void)
{
    for (int i = 0; i < FAST_NOPS; i++) __asm__ volatile("nop");
}

static const char *TAG = "copper_jtag";

/* Warn once if the core is not running at the rate the data clock was tuned for. */
static void clk_check(void)
{
    static bool warned;
    const int mhz = (int)esp_rom_get_cpu_ticks_per_us();
    if (!warned && mhz != JTAG_TUNED_MHZ) {
        ESP_LOGW(TAG, "CPU is %d MHz, not %d: the JTAG data clock is %d/%d of its tuned rate "
                      "(a load may report CRC_ERR)", mhz, JTAG_TUNED_MHZ, JTAG_TUNED_MHZ, mhz);
        warned = true;
    }
}

/* One data clock with TMS low; returns TDO sampled before the rising edge. */
static inline int clk_fast(int tdi)
{
    REG_WRITE(tdi ? GPIO_OUT_W1TS_REG : GPIO_OUT_W1TC_REG, 1u << PIN_FPGA_TDI);
    nops();
    int tdo = (REG_READ(GPIO_IN_REG) >> PIN_FPGA_TDO) & 1;
    REG_WRITE(GPIO_OUT1_W1TS_REG, 1u << (PIN_FPGA_TCK - 32));
    nops();
    REG_WRITE(GPIO_OUT1_W1TC_REG, 1u << (PIN_FPGA_TCK - 32));
    return tdo;
}

/* Clock out nbits of b (MSB first) with TMS low, TDO not read: the bulk
 * write path (bitstream, flash page data). The caller sends the last bit. */
static void shift_out(const uint8_t *b, size_t nbits)
{
    for (size_t i = 0; i < nbits; i++) {
        REG_WRITE((b[i >> 3] >> (7 - (i & 7))) & 1 ? GPIO_OUT_W1TS_REG : GPIO_OUT_W1TC_REG, 1u << PIN_FPGA_TDI);
        nops();
        REG_WRITE(GPIO_OUT1_W1TS_REG, 1u << (PIN_FPGA_TCK - 32));
        nops();
        REG_WRITE(GPIO_OUT1_W1TC_REG, 1u << (PIN_FPGA_TCK - 32));
    }
}

/* One user of the JTAG pins at a time (self-test ID read vs serial/SD load). */
static StaticSemaphore_t lock_buf;
static SemaphoreHandle_t lock;
__attribute__((constructor)) static void lock_init(void) { lock = xSemaphoreCreateMutexStatic(&lock_buf); }
#define LOCK()   do { clk_check(); xSemaphoreTake(lock, portMAX_DELAY); } while (0)
#define UNLOCK() xSemaphoreGive(lock)

static int clk(int tms, int tdi)
{
    gpio_set_level(PIN_FPGA_TMS, tms);
    gpio_set_level(PIN_FPGA_TDI, tdi);
    esp_rom_delay_us(HALF_US);
    int tdo = gpio_get_level(PIN_FPGA_TDO);
    gpio_set_level(PIN_FPGA_TCK, 1);
    esp_rom_delay_us(HALF_US);
    gpio_set_level(PIN_FPGA_TCK, 0);
    return tdo;
}

static void pins_drive(void)
{
    gpio_set_level(PIN_FPGA_TCK, 0);
    gpio_set_level(PIN_FPGA_TMS, 1);
    gpio_set_level(PIN_FPGA_TDI, 1);
    const gpio_config_t out = {
        .pin_bit_mask = (1ULL << PIN_FPGA_TCK) | (1ULL << PIN_FPGA_TMS) | (1ULL << PIN_FPGA_TDI),
        .mode = GPIO_MODE_OUTPUT,
    };
    const gpio_config_t in = {
        .pin_bit_mask = (1ULL << PIN_FPGA_TDO),
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_ENABLE,   /* U9 passes a high only to ~2.4 V; the pull-up restores it */
    };
    ESP_ERROR_CHECK(gpio_config(&out));
    ESP_ERROR_CHECK(gpio_config(&in));
    for (int i = 0; i < 5; i++) clk(1, 1);       /* Test-Logic-Reset */
    clk(0, 1);                                   /* Run-Test/Idle */
}

static void pins_release(void)
{
    for (int i = 0; i < 5; i++) clk(1, 1);       /* back to Test-Logic-Reset */
    const gpio_config_t hiz = {
        .pin_bit_mask = (1ULL << PIN_FPGA_TCK) | (1ULL << PIN_FPGA_TMS) |
                        (1ULL << PIN_FPGA_TDI) | (1ULL << PIN_FPGA_TDO),
        .mode = GPIO_MODE_INPUT,
    };
    esp_gpio_revoke(hiz.pin_bit_mask);           /* outputs stay "reserved" in IDF 6: free them first */
    ESP_ERROR_CHECK(gpio_config(&hiz));
}

/* Idle -> shift an 8-bit instruction (LSB first) -> Idle. */
static void ir(uint8_t op)
{
    clk(1, 1); clk(1, 1); clk(0, 1); clk(0, 1);  /* Select-DR, Select-IR, Capture-IR, Shift-IR */
    for (int i = 0; i < 8; i++) clk(i == 7, (op >> i) & 1);
    clk(1, 1); clk(0, 1);                        /* Update-IR, Idle */
}

/* Idle -> read 32 bits of the selected DR -> Idle. */
static uint32_t dr32(void)
{
    clk(1, 1); clk(0, 1); clk(0, 1);             /* Select-DR, Capture-DR, Shift-DR */
    uint32_t v = 0;
    for (int i = 0; i < 32; i++) v |= (uint32_t)clk(i == 31, 1) << i;
    clk(1, 1); clk(0, 1);                        /* Update-DR, Idle */
    return v;
}

static void idle(int n) { while (n--) clk(0, 1); }

esp_err_t fpga_jtag_read_idcode(uint32_t *idcode)
{
    LOCK();
    /* U9 check: R19/R23 (10k) pull TMS/TDI high on the FPGA side. With the
     * ESP pins as inputs with ~45k pull-downs they read 1 only if U9 is on. */
    const gpio_config_t probe = {
        .pin_bit_mask = (1ULL << PIN_FPGA_TMS) | (1ULL << PIN_FPGA_TDI),
        .mode = GPIO_MODE_INPUT,
        .pull_down_en = GPIO_PULLDOWN_ENABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&probe));
    esp_rom_delay_us(100);
    ESP_LOGI(TAG, "U9 probe: TMS=%d TDI=%d (1 = connected through U9)",
             gpio_get_level(PIN_FPGA_TMS), gpio_get_level(PIN_FPGA_TDI));

    /* After Test-Logic-Reset the IDCODE register is in the DR path. */
    pins_drive();
    uint32_t id = dr32();
    pins_release();
    UNLOCK();

    *idcode = id;
    return id == FPGA_JTAG_IDCODE_GW2A18 ? ESP_OK : ESP_ERR_NOT_FOUND;
}

/* Gowin JTAG instructions and status bits (UG290, TN653; sequence as in
 * openFPGALoader src/gowin.cpp). Each command is followed by 6 Idle clocks:
 * the FPGA executes it while TCK runs in Run-Test/Idle. */
#define GW_CONFIG_ENABLE  0x15
#define GW_CONFIG_DISABLE 0x3A
#define GW_ERASE_SRAM     0x05
#define GW_XFER_DONE      0x09
#define GW_INIT_ADDR      0x12
#define GW_XFER_WRITE     0x17
#define GW_STATUS         0x41
#define GW_NOOP           0x02
#define GW_READ_IDCODE    0x11
#define GW_READ_USERCODE  0x13
#define GW_SPI_MODE       0x16   /* GW2A: Shift-DR drives the config flash as SPI (openFPGALoader) */
#define GW_RELOAD         0x3C
#define GW_ST_CRC_ERR     (1u << 0)
#define GW_ST_MEM_ERASE   (1u << 5)
#define GW_ST_EDIT_MODE   (1u << 7)
#define GW_ST_DONE_FINAL  (1u << 13)

static void cmd(uint8_t op) { ir(op); idle(6); }
static uint32_t status(void) { cmd(GW_STATUS); return dr32(); }

/* Idle -> shift n bits of v into the selected DR, LSB first -> Idle. */
static void dr_write(uint32_t v, int n)
{
    clk(1, 1); clk(0, 1); clk(0, 1);
    for (int i = 0; i < n; i++) clk(i == n - 1, (v >> i) & 1);
    clk(1, 1); clk(0, 1);
}

static bool poll(uint32_t mask, uint32_t want, const char *what)
{
    uint32_t st = 0;
    for (int i = 0; i < 1000; i++) {
        if (((st = status()) & mask) == want) return true;
        idle(250);                               /* ~1 ms */
    }
    ESP_LOGE(TAG, "load: timeout waiting for %s (status 0x%08" PRIX32 ")", what, st);
    return false;
}

/* After a failed flash boot (CRC_ERR) the GW2A keeps retrying it: an SRAM
 * load never starts and instruction 0x16 cannot reach the flash. This
 * undocumented sequence clears that state (openFPGALoader gw2a_force_state). */
static void gw2a_force_state(void)
{
    if (!(status() & GW_ST_CRC_ERR)) return;
    ESP_LOGW(TAG, "CRC_ERR set (failed flash boot): forcing the GW2A out of it");
    cmd(GW_CONFIG_DISABLE); cmd(0); cmd(GW_READ_IDCODE); dr32(); status();
    cmd(GW_CONFIG_DISABLE); cmd(0); status(); cmd(GW_READ_IDCODE); dr32();
    cmd(GW_CONFIG_ENABLE); cmd(GW_RELOAD); cmd(GW_NOOP);
    cmd(GW_CONFIG_DISABLE); cmd(GW_NOOP);
    cmd(GW_READ_IDCODE); dr32(); cmd(GW_NOOP); cmd(GW_READ_IDCODE); dr32();
    ESP_LOGI(TAG, "status after force: 0x%08" PRIX32, status());
}

/* Erase the SRAM image (also stops the FPGA driving the config flash). */
static bool erase_sram(void)
{
    gw2a_force_state();
    cmd(GW_CONFIG_ENABLE);
    if (!poll(GW_ST_EDIT_MODE, GW_ST_EDIT_MODE, "edit mode")) return false;
    cmd(GW_ERASE_SRAM); cmd(GW_NOOP);
    if (!poll(GW_ST_MEM_ERASE, GW_ST_MEM_ERASE, "erase")) return false;
    cmd(GW_XFER_DONE); cmd(GW_NOOP);
    cmd(GW_CONFIG_DISABLE); cmd(GW_NOOP);
    return poll(GW_ST_EDIT_MODE, 0, "edit mode off");
}

/* A packed bitstream starts (after the FF preamble) with the sync word and
 * the device ID check: A5 C3, 06 00 00 00, IDCODE. Refuses a garbage or
 * wrong-device image (e.g. a GW5A Rev2 build) before anything is erased. */
static bool bitstream_ok(const uint8_t *b, size_t len)
{
    if (!b || len < 10) return false;
    for (size_t i = 0; i < 64 && i + 10 <= len; i++) {
        if (b[i] != 0xA5 || b[i + 1] != 0xC3) continue;
        const uint32_t id = (uint32_t)b[i + 6] << 24 | (uint32_t)b[i + 7] << 16 | b[i + 8] << 8 | b[i + 9];
        if (b[i + 2] == 0x06 && id == FPGA_JTAG_IDCODE_GW2A18) return true;
        ESP_LOGE(TAG, "bitstream is for IDCODE 0x%08" PRIX32 ", not the GW2A-18", id);
        return false;
    }
    ESP_LOGE(TAG, "not a Gowin bitstream (no sync word in the first 64 bytes)");
    return false;
}

/* SRAM load from a packed bitstream (.fs bits MSB first); pins driven. */
static esp_err_t load(const uint8_t *bits, size_t len, uint32_t sum)
{
    esp_err_t err = ESP_FAIL;
    ESP_LOGI(TAG, "load: %u bits, checksum 0x%04" PRIX32 ", status before 0x%08" PRIX32,
             (unsigned)(8 * len), sum, status());
    if (!erase_sram()) goto out;

    cmd(GW_CONFIG_ENABLE); cmd(GW_INIT_ADDR); cmd(GW_XFER_WRITE);
    clk(1, 1); clk(0, 1); clk(0, 1);             /* Select-DR, Capture-DR, Shift-DR */
    const int64_t t0 = esp_timer_get_time();
    for (size_t a = 0; a < len; a += 0x10000) {  /* 512 kbit, then let the idle task run */
        const size_t n = len - a > 0x10000 ? 0x10000 : len - a;
        shift_out(bits + a, 8 * n - (a + n == len));   /* the very last bit goes with TMS=1 */
        vTaskDelay(1);                           /* TCK parked low */
    }
    clk(1, bits[len - 1] & 1);                   /* last bit -> Exit1-DR */
    clk(1, 1); clk(0, 1);                        /* Update-DR, Idle */
    cmd(0x0A); dr_write(sum, 32); cmd(0x08);     /* checksum (usercode), as openFPGALoader */
    cmd(GW_CONFIG_DISABLE); cmd(GW_NOOP);
    idle(1000);

    const uint32_t st = status();
    ESP_LOGI(TAG, "load: written in %u ms, status 0x%08" PRIX32 " (DONE_FINAL=%d CRC_ERR=%d)",
             (unsigned)((esp_timer_get_time() - t0) / 1000), st, !!(st & GW_ST_DONE_FINAL), !!(st & GW_ST_CRC_ERR));
    if ((st & GW_ST_DONE_FINAL) && !(st & GW_ST_CRC_ERR)) err = ESP_OK;
out:
    if (err != ESP_OK) { cmd(GW_CONFIG_DISABLE); cmd(GW_NOOP); }   /* never leave it in edit mode */
    return err;
}

esp_err_t fpga_jtag_load_sram_bin(const uint8_t *bits, size_t len, uint32_t sum)
{
    if (!bitstream_ok(bits, len)) return ESP_ERR_INVALID_ARG;
    LOCK();
    pins_drive();
    esp_err_t err = load(bits, len, sum);
    if (err != ESP_OK) {                         /* the image is in RAM: one more try is cheap */
        ESP_LOGW(TAG, "load: failed, retrying once");
        err = load(bits, len, sum);
    }
    pins_release();
    UNLOCK();
    return err;
}

/* Pack a .fs file ("//" header lines, then '0'/'1' text) into PSRAM, MSB
 * first, taking the header CheckSum. NULL on error. */
static uint8_t *fs_read(const char *path, size_t *len, uint32_t *sum)
{
    FILE *f = fopen(path, "r");
    if (!f) {
        ESP_LOGE(TAG, "load: cannot open %s", path);
        return NULL;
    }
    fseek(f, 0, SEEK_END);
    const long fsize = ftell(f);
    rewind(f);
    /* A .fs picked up from the card is not bounded by the console's MAX_BYTES. */
    if (fsize <= 0 || (unsigned long)fsize > 8u * 1024u * 1024u) {
        ESP_LOGE(TAG, "load: %s is %ld bytes, not a bitstream", path, fsize);
        fclose(f);
        return NULL;
    }
    uint8_t *buf = heap_caps_calloc(1, fsize / 8 + 1, MALLOC_CAP_SPIRAM);
    char *chunk = malloc(4096);
    size_t nbits = 0, n;
    if (buf && chunk) {
        char hdr[80];
        size_t hn = 0;
        bool bol = true, comment = false;
        *sum = 0;
        while ((n = fread(chunk, 1, 4096, f)) > 0) {
            for (size_t i = 0; i < n; i++) {
                const char c = chunk[i];
                if (c == '\n' || c == '\r') {
                    if (comment) { hdr[hn] = 0; sscanf(hdr, "//CheckSum: %" SCNx32, sum); }
                    bol = true; comment = false; hn = 0;
                    continue;
                }
                if (bol) comment = c == '/';
                bol = false;
                if (comment) {
                    if (hn < sizeof hdr - 1) hdr[hn++] = c;
                } else if (c == '0' || c == '1') {
                    if (c == '1') buf[nbits >> 3] |= 0x80 >> (nbits & 7);
                    nbits++;
                }
            }
        }
    }
    fclose(f);
    free(chunk);
    if (!buf || nbits == 0 || nbits % 8) {
        ESP_LOGE(TAG, "load: %s: %s", path, buf ? "no whole-byte bitstream in it" : "no PSRAM");
        heap_caps_free(buf);
        return NULL;
    }
    *len = nbits / 8;
    return buf;
}

esp_err_t fpga_jtag_load_sram_fs(const char *path)
{
    size_t len;
    uint32_t sum;
    uint8_t *bits = fs_read(path, &len, &sum);
    if (!bits) return ESP_FAIL;
    esp_err_t err = fpga_jtag_load_sram_bin(bits, len, sum);
    heap_caps_free(bits);
    return err;
}

/* ---- Config flash through the FPGA (GW2A instruction 0x16) -------------
 * One SPI transaction per Shift-DR (CS low while in it): tx out MSB first,
 * then nrx bytes in. TDO lags by one bit. Entered via Exit2-DR, as
 * openFPGALoader. */
static void spi(const uint8_t *tx, size_t ntx, uint8_t *rx, size_t nrx)
{
    if (!tx || ntx == 0) return;                 /* 8*ntx-1 would underflow and read tx[-1] */
    cmd(GW_SPI_MODE);
    clk(1, 1); clk(0, 1); clk(1, 1); clk(0, 1); clk(1, 1); clk(0, 1);  /* Select, Capture, Exit1, Pause, Exit2, Shift-DR */
    if (!rx) {
        shift_out(tx, 8 * ntx - 1);
        clk(1, tx[ntx - 1] & 1);                 /* last bit -> Exit1-DR */
    } else {
        shift_out(tx, 8 * ntx);
        memset(rx, 0, nrx);
        const size_t n = 8 * nrx + 8;            /* 1 lag bit, the data, padding */
        for (size_t j = 0; j < n; j++) {
            int tdo = j == n - 1 ? clk(1, 0) : clk_fast(0);
            if (tdo && j >= 1 && j <= 8 * nrx) rx[(j - 1) >> 3] |= 0x80 >> ((j - 1) & 7);
        }
    }
    clk(1, 1); clk(0, 1);                        /* Update-DR, Idle */
}

static void flash_cmd(uint8_t c) { spi(&c, 1, NULL, 0); }
static uint8_t flash_sr(void) { uint8_t c = 0x05, r; spi(&c, 1, &r, 1); return r; }

esp_err_t fpga_jtag_read_usercode(uint32_t *usercode)
{
    if (!usercode) return ESP_ERR_INVALID_ARG;
    LOCK();
    pins_drive();
    cmd(GW_READ_USERCODE);
    uint32_t uc = dr32();
    cmd(GW_NOOP);
    pins_release();
    UNLOCK();
    *usercode = uc;
    return ESP_OK;
}

esp_err_t fpga_jtag_read_flash_uid(uint8_t jedec[3], uint8_t uid[8])
{
    if (!jedec || !uid) return ESP_ERR_INVALID_ARG;
    memset(jedec, 0, 3);
    memset(uid, 0, 8);

    LOCK();
    pins_drive();
    cmd(GW_CONFIG_ENABLE);
    const uint8_t rd_jedec = 0x9F;
    spi(&rd_jedec, 1, jedec, 3);
    esp_err_t err = (jedec[0] != 0x00 && jedec[0] != 0xFF) ? ESP_OK : ESP_ERR_NOT_FOUND;
    if (err == ESP_OK) {
        /* Standard Winbond/GigaDevice Read Unique ID: 0x4B + 4 dummy bytes -> 8-byte UID */
        const uint8_t rd_uid[5] = { 0x4B, 0x00, 0x00, 0x00, 0x00 };
        spi(rd_uid, sizeof rd_uid, uid, 8);
    }
    cmd(GW_CONFIG_DISABLE);
    cmd(GW_NOOP);
    pins_release();
    UNLOCK();
    return err;
}

static bool flash_wait(int timeout_ms, const char *what)
{
    const int64_t end = esp_timer_get_time() + 1000LL * timeout_ms;
    uint8_t sr;
    while ((sr = flash_sr()) & 1) {              /* WIP */
        if (esp_timer_get_time() > end) {
            ESP_LOGE(TAG, "flash: timeout in %s (SR 0x%02X)", what, sr);
            return false;
        }
        if (timeout_ms >= 1000) vTaskDelay(1);
    }
    return true;
}

esp_err_t fpga_jtag_write_flash_bin(const uint8_t *bits, size_t len)
{
    if (!bits || len == 0 || len > 0x1000000) return ESP_ERR_INVALID_ARG;
    if (!bitstream_ok(bits, len)) return ESP_ERR_INVALID_ARG;
    uint8_t *buf = malloc(4 + 4096);
    if (!buf) return ESP_ERR_NO_MEM;
    esp_err_t err = ESP_FAIL;
    const int64_t t0 = esp_timer_get_time();

    LOCK();
    pins_drive();
    if (!erase_sram()) goto out;
    flash_cmd(0x66); flash_cmd(0x99);            /* reset enable, reset */
    esp_rom_delay_us(100);
    uint8_t c = 0x9F, id[3];
    spi(&c, 1, id, 3);
    uint8_t sr = flash_sr();
    ESP_LOGI(TAG, "flash: JEDEC ID %02X %02X %02X, SR 0x%02X, %u bytes to write",
             id[0], id[1], id[2], sr, (unsigned)len);
    if (id[0] == 0x00 || id[0] == 0xFF) {
        ESP_LOGE(TAG, "flash: no flash answering");
        goto out;
    }
    if (sr & 0x7C) {                             /* block protect bits */
        flash_cmd(0x06);
        const uint8_t wr[2] = { 0x01, 0x00 };
        spi(wr, 2, NULL, 0);
        if (!flash_wait(100, "unprotect")) goto out;
        ESP_LOGI(TAG, "flash: protection cleared, SR 0x%02X", flash_sr());
    }

    for (size_t a = 0; a < len; a += 0x10000) {  /* 64 KB block erase */
        flash_cmd(0x06);
        const uint8_t e[4] = { 0xD8, a >> 16, a >> 8, a };
        spi(e, 4, NULL, 0);
        if (!flash_wait(3000, "erase")) goto out;
    }
    ESP_LOGI(TAG, "flash: erased %u KB in %u ms", (unsigned)((len + 0xFFFF) >> 16) * 64,
             (unsigned)((esp_timer_get_time() - t0) / 1000));

    for (size_t a = 0; a < len; a += 256) {      /* page program */
        size_t n = len - a > 256 ? 256 : len - a;
        buf[0] = 0x02; buf[1] = a >> 16; buf[2] = a >> 8; buf[3] = a;
        memcpy(buf + 4, bits + a, n);
        flash_cmd(0x06);
        spi(buf, 4 + n, NULL, 0);
        if (!flash_wait(50, "program")) goto out;
        if ((a & 0x0FFF) == 0) vTaskDelay(1);
    }
    ESP_LOGI(TAG, "flash: written in %u ms", (unsigned)((esp_timer_get_time() - t0) / 1000));

    for (size_t a = 0; a < len; a += 4096) {     /* verify */
        size_t n = len - a > 4096 ? 4096 : len - a;
        const uint8_t rd[4] = { 0x03, a >> 16, a >> 8, a };
        spi(rd, 4, buf, n);
        if (memcmp(buf, bits + a, n)) {
            size_t i = 0;
            while (buf[i] == bits[a + i]) i++;
            ESP_LOGE(TAG, "flash: verify failed at 0x%06X: read %02X, want %02X",
                     (unsigned)(a + i), buf[i], bits[a + i]);
            goto out;
        }
        vTaskDelay(1);
    }
    ESP_LOGI(TAG, "flash: verified in %u ms", (unsigned)((esp_timer_get_time() - t0) / 1000));
    err = ESP_OK;
out:
    /* Reload from flash only when the write actually landed.  A reload after an
     * early failure booted a half-written or protected image and turned a clean
     * error into an unconfigured FPGA. */
    if (err == ESP_OK) {
        cmd(GW_RELOAD); cmd(GW_NOOP);                /* reboot the FPGA from the flash */
        uint32_t st = 0;
        /* up to 10 s: a 7.3 Mbit image takes 2.9 s at the default 2.5 MHz loading rate */
        for (int i = 0; i < 1000 && !((st = status()) & GW_ST_DONE_FINAL); i++) vTaskDelay(pdMS_TO_TICKS(10));
        ESP_LOGI(TAG, "flash: after reload status 0x%08" PRIX32 " (DONE_FINAL=%d CRC_ERR=%d)",
                 st, !!(st & GW_ST_DONE_FINAL), !!(st & GW_ST_CRC_ERR));
        if (!(st & GW_ST_DONE_FINAL) || (st & GW_ST_CRC_ERR)) err = ESP_FAIL;
    } else {
        ESP_LOGE(TAG, "flash: write failed, leaving the FPGA as it is (no reload)");
        cmd(GW_NOOP);
    }
    pins_release();
    UNLOCK();
    free(buf);
    return err;
}
