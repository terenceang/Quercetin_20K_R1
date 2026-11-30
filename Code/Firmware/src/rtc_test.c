/*
 * rtc_test - DS3231MZ RTC bring-up test (PRD 3.3: addr 0x68, I2C GPIO 1/2).
 */
#include "rtc_test.h"

#include <string.h>
#include <time.h>

#include "esp_log.h"
#include "esp_check.h"
#include "esp_timer.h"
#include "driver/i2c_master.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/queue.h"

#include "a2_web_input.h"
#include "boards_pins.h"
#include "q2e_protocol.h"

static const char *TAG = "copper_rtc";

#define RTC_I2C_ADDR      0x68   /* DS3231MZ fixed address */
#define I2C_SPEED_HZ      (100 * 1000)
#define I2C_TIMEOUT_MS    200

/* DS3231 register map (subset) */
#define DS3231_REG_SECONDS 0x00
#define DS3231_REG_CONTROL 0x0E
#define DS3231_REG_STATUS  0x0F
#define DS3231_REG_TEMP    0x11
#define DS3231_STATUS_OSF  0x80 /* oscillator stopped: no VCC or battery since last set */
#define DS3231_CONTROL_EOSC 0x80 /* 1 = oscillator stops when running on VBAT */

static i2c_master_bus_handle_t s_bus;
static i2c_master_dev_handle_t s_dev;
static bool s_ready;   /* probe passed: s_bus and s_dev are usable */
static SemaphoreHandle_t s_bus_mux;   /* guards the one-time bring-up above */

static uint8_t bcd2bin(uint8_t v)
{
    return (uint8_t)((v >> 4) * 10 + (v & 0x0F));
}

static uint8_t bin2bcd(uint8_t v)
{
    return (uint8_t)(((v / 10) << 4) | (v % 10));
}

/* DS3231 hours to 0-23: it may run 12-hour (bit 6 set), with bit 5 = PM. */
static uint8_t hour24(uint8_t reg)
{
    if (!(reg & 0x40)) return bcd2bin(reg & 0x3F);
    uint8_t h = bcd2bin(reg & 0x1F) % 12;
    return (uint8_t)((reg & 0x20) ? h + 12 : h);
}

/* 0-23 to DS3231 hours, in the mode the software chose (the mode is its to keep). */
static uint8_t hour_reg(uint8_t h, bool mode12)
{
    if (!mode12) return bin2bcd(h);
    uint8_t h12 = h % 12 ? h % 12 : 12;
    return (uint8_t)(0x40 | (h >= 12 ? 0x20 : 0) | bin2bcd(h12));
}

static esp_err_t rtc_read(uint8_t reg, uint8_t *buf, size_t len)
{
    return i2c_master_transmit_receive(s_dev, &reg, 1, buf, len, I2C_TIMEOUT_MS);
}

static esp_err_t rtc_write(uint8_t reg, const uint8_t *buf, size_t len)
{
    uint8_t tmp[9];
    if (len > sizeof tmp - 1) return ESP_ERR_INVALID_SIZE;   /* was an unchecked stack smash */
    tmp[0] = reg;
    memcpy(&tmp[1], buf, len);
    return i2c_master_transmit(s_dev, tmp, len + 1, I2C_TIMEOUT_MS);
}

/**
 * Create the I2C bus and the DS3231 device once, then probe it. Re-entrant:
 * the boot test, the web API and the FPGA sync all come through here, and a
 * second i2c_new_master_bus would fail (and leak) on the same pins.
 */
static esp_err_t rtc_bus_init(void)
{
    if (s_ready) return ESP_OK;
    /* The comment above promised re-entrancy, but without a lock two first
     * callers (boot test and HTTP) could both create the bus, and the loser
     * logged a hard error for the life of the boot. */
    if (!s_bus_mux) {
        static portMUX_TYPE mux_init = portMUX_INITIALIZER_UNLOCKED;
        portENTER_CRITICAL(&mux_init);
        if (!s_bus_mux) {
            static StaticSemaphore_t mux_buf;
            s_bus_mux = xSemaphoreCreateMutexStatic(&mux_buf);
        }
        portEXIT_CRITICAL(&mux_init);
    }
    if (s_bus_mux && xSemaphoreTake(s_bus_mux, pdMS_TO_TICKS(2000)) != pdTRUE) {
        return ESP_ERR_TIMEOUT;
    }
    esp_err_t result = ESP_OK;
    if (s_ready) goto done;

    if (!s_bus) {
        const i2c_master_bus_config_t bus_cfg = {
            .i2c_port = -1, /* auto-select */
            .sda_io_num = PIN_I2C_SDA,
            .scl_io_num = PIN_I2C_SCL,
            .clk_source = I2C_CLK_SRC_DEFAULT,
            .glitch_ignore_cnt = 7,
            .flags.enable_internal_pullup = true, /* backup for the external 4.7 kohm pair */
        };
        result = i2c_new_master_bus(&bus_cfg, &s_bus);
        if (result == ESP_ERR_INVALID_STATE) {
            /* Already created by a caller that beat us to the lock before this
             * guard existed: adopt it rather than fail. */
            result = ESP_OK;
        } else if (result != ESP_OK) {
            ESP_LOGE(TAG, "i2c bus: %s", esp_err_to_name(result));
            goto done;
        }
    }

    if (!s_dev) {
        const i2c_device_config_t dev_cfg = {
            .dev_addr_length = I2C_ADDR_BIT_LEN_7,
            .device_address = RTC_I2C_ADDR,
            .scl_speed_hz = I2C_SPEED_HZ,
        };
        result = i2c_master_bus_add_device(s_bus, &dev_cfg, &s_dev);
        if (result != ESP_OK && result != ESP_ERR_INVALID_STATE) {
            ESP_LOGE(TAG, "i2c dev: %s", esp_err_to_name(result));
            goto done;
        }
        result = ESP_OK;
    }

    result = i2c_master_probe(s_bus, RTC_I2C_ADDR, I2C_TIMEOUT_MS);
    if (result != ESP_OK) {
        ESP_LOGE(TAG, "No ACK at 0x%02X: DS3231MZ not found (%s)",
                 RTC_I2C_ADDR, esp_err_to_name(result));
        goto done;
    }
    ESP_LOGI(TAG, "DS3231MZ acknowledged at 0x%02X (I2C %dkHz, SDA %d / SCL %d)",
             RTC_I2C_ADDR, I2C_SPEED_HZ / 1000, PIN_I2C_SDA, PIN_I2C_SCL);
    s_ready = true;
done:
    if (s_bus_mux) xSemaphoreGive(s_bus_mux);
    return result;
}

esp_err_t rtc_test_run(void)
{
    ESP_RETURN_ON_ERROR(rtc_bus_init(), TAG, "rtc bus");

    /* Time registers 0x00-0x06: seconds, minutes, hours, dow, date, month, year */
    uint8_t t[7];
    ESP_RETURN_ON_ERROR(rtc_read(DS3231_REG_SECONDS, t, sizeof(t)), TAG, "read time");
    bool hour12 = t[2] & 0x40;
    int hh = hour24(t[2]);
    ESP_LOGI(TAG, "RTC time: 20%02u-%02u-%02u (dow %u) %02u:%02u:%02u %s",
             bcd2bin(t[6]), bcd2bin(t[5] & 0x1F), bcd2bin(t[4]),
             bcd2bin(t[3]), hh, bcd2bin(t[1]), bcd2bin(t[0] & 0x7F),
             hour12 ? "12h" : "24h");

    /* Oscillator-stop flag: set means the RTC lost power since last set. */
    uint8_t status = 0;
    ESP_RETURN_ON_ERROR(rtc_read(DS3231_REG_STATUS, &status, 1), TAG, "read status");
    bool osf = status & DS3231_STATUS_OSF;
    ESP_LOGI(TAG, "Status: OSF=%u (%s)", (unsigned)!!osf,
             osf ? "oscillator stopped: no valid time until NTP or the web UI sets it"
                 : "oscillator ran continuously");

    /* EOSC must be 0 or the clock halts whenever VCC is removed (battery mode). */
    uint8_t control = 0;
    ESP_RETURN_ON_ERROR(rtc_read(DS3231_REG_CONTROL, &control, 1), TAG, "read control");
    if (control & DS3231_CONTROL_EOSC) {
        ESP_LOGW(TAG, "Control 0x%02X: EOSC set, clearing so the clock runs on battery", control);
        control &= (uint8_t)~DS3231_CONTROL_EOSC;
        ESP_RETURN_ON_ERROR(rtc_write(DS3231_REG_CONTROL, &control, 1), TAG, "clear EOSC");
    }

    /* Built-in temperature sensor proves the analog section is alive. */
    uint8_t temp_raw[2];
    ESP_RETURN_ON_ERROR(rtc_read(DS3231_REG_TEMP, temp_raw, sizeof(temp_raw)),
                        TAG, "read temp");
    float temp_c = (int8_t)temp_raw[0] + ((temp_raw[1] >> 6) * 0.25f);
    ESP_LOGI(TAG, "Temperature: %.2f C", temp_c);

    /* Tick check: the seconds register must advance (proves the 32.768 kHz
     * oscillator is running on VCC). */
    uint8_t sec_before = bcd2bin(t[0] & 0x7F);
    vTaskDelay(pdMS_TO_TICKS(1100));
    uint8_t sec_now = 0;
    ESP_RETURN_ON_ERROR(rtc_read(DS3231_REG_SECONDS, &sec_now, 1), TAG, "read seconds");
    sec_now = bcd2bin(sec_now & 0x7F);
    if (sec_now == sec_before) {
        ESP_LOGE(TAG, "Clock did not tick (%02u -> %02u)", sec_before, sec_now);
        return ESP_ERR_INVALID_STATE;
    }
    ESP_LOGI(TAG, "Tick check OK: %02u -> %02u", sec_before, sec_now);

    /* Bus stays initialised: the future clock service (and TUSB320 on rev2)
     * share this bus. */
    return ESP_OK;
}

esp_err_t rtc_program_from_system_time(int32_t tz_offset_hours)
{
    time_t now = time(NULL);
    if (now < 1700000000) { /* before ~Nov 2023: system clock not synced */
        ESP_LOGE(TAG, "System time not synced (%lld), refusing to program RTC",
                 (long long)now);
        return ESP_ERR_INVALID_STATE;
    }
    time_t local = now + tz_offset_hours * 3600;

    ESP_RETURN_ON_ERROR(rtc_bus_init(), TAG, "init");

    /* Battery check: after a power-off, the drift between the RTC and NTP shows
     * whether VBAT kept the clock running (expect a few seconds at most). */
    uint8_t old[7];
    ESP_RETURN_ON_ERROR(rtc_read(DS3231_REG_SECONDS, old, sizeof(old)), TAG, "read old");
    struct tm tm_rtc = {
        .tm_sec = bcd2bin(old[0] & 0x7F), .tm_min = bcd2bin(old[1]),
        .tm_hour = hour24(old[2]), .tm_mday = bcd2bin(old[4]),
        .tm_mon = bcd2bin(old[5] & 0x1F) - 1, .tm_year = bcd2bin(old[6]) + 100,
    };
    long long drift = (long long)(mktime(&tm_rtc) - local); /* TZ unset: mktime is UTC */
    ESP_LOGI(TAG, "RTC vs NTP before sync: %+lld s", drift);
    struct tm tm_local;
    gmtime_r(&local, &tm_local);

    ESP_RETURN_ON_ERROR(rtc_set_time(&tm_local), TAG, "write time");

    uint8_t rd[7];
    ESP_RETURN_ON_ERROR(rtc_read(DS3231_REG_SECONDS, rd, sizeof(rd)), TAG, "verify");
    ESP_LOGI(TAG, "RTC programmed: 20%02u-%02u-%02u %02u:%02u:%02u (UTC%+d)",
             bcd2bin(rd[6]), bcd2bin(rd[5] & 0x1F), bcd2bin(rd[4]),
             hour24(rd[2]), bcd2bin(rd[1]), bcd2bin(rd[0] & 0x7F),
             (int)tz_offset_hours);
    return ESP_OK;
}

esp_err_t rtc_get_info(char *dt_buf, size_t dt_len, float *temp_c, bool *osf)
{
    ESP_RETURN_ON_ERROR(rtc_bus_init(), TAG, "rtc bus");

    uint8_t t[7];
    esp_err_t err = rtc_read(DS3231_REG_SECONDS, t, sizeof(t));
    if (err != ESP_OK) return err;

    int hh = hour24(t[2]);

    if (dt_buf && dt_len > 0) {
        snprintf(dt_buf, dt_len, "20%02u-%02u-%02u %02u:%02u:%02u",
                 bcd2bin(t[6]), bcd2bin(t[5] & 0x1F), bcd2bin(t[4]),
                 hh, bcd2bin(t[1]), bcd2bin(t[0] & 0x7F));
    }

    if (osf) {
        uint8_t status = 0;
        if (rtc_read(DS3231_REG_STATUS, &status, 1) == ESP_OK) {
            *osf = (status & DS3231_STATUS_OSF) != 0;
        } else {
            *osf = false;
        }
    }

    if (temp_c) {
        uint8_t temp_raw[2];
        if (rtc_read(DS3231_REG_TEMP, temp_raw, sizeof(temp_raw)) == ESP_OK) {
            *temp_c = (int8_t)temp_raw[0] + ((temp_raw[1] >> 6) * 0.25f);
        } else {
            *temp_c = 0.0f;
        }
    }
    return ESP_OK;
}

esp_err_t rtc_set_time(const struct tm *timeinfo)
{
    ESP_RETURN_ON_ERROR(rtc_bus_init(), TAG, "rtc bus");

    uint8_t old_hours = 0;
    ESP_RETURN_ON_ERROR(rtc_read(DS3231_REG_SECONDS + 2, &old_hours, 1), TAG, "read mode");

    const uint8_t regs[7] = {
        bin2bcd((uint8_t)timeinfo->tm_sec),
        bin2bcd((uint8_t)timeinfo->tm_min),
        hour_reg((uint8_t)timeinfo->tm_hour, old_hours & 0x40),
        bin2bcd((uint8_t)(timeinfo->tm_wday + 1)),
        bin2bcd((uint8_t)timeinfo->tm_mday),
        bin2bcd((uint8_t)(timeinfo->tm_mon + 1)),
        bin2bcd((uint8_t)((timeinfo->tm_year + 1900) % 100)),
    };
    esp_err_t err = rtc_write(DS3231_REG_SECONDS, regs, sizeof(regs));
    if (err != ESP_OK) return err;

    /* Clear OSF only.  Writing zero over the whole status register also took the
     * 32 kHz enable, the alarm flags and the alarm interrupts with it. */
    uint8_t status = 0;
    if (rtc_read(DS3231_REG_STATUS, &status, 1) == ESP_OK) {
        status &= (uint8_t)~DS3231_STATUS_OSF;
        rtc_write(DS3231_REG_STATUS, &status, 1);
    }
    return ESP_OK;
}

esp_err_t rtc_sync_from_epoch(time_t epoch, int32_t tz_offset_hours)
{
    time_t local = epoch + tz_offset_hours * 3600;
    struct tm tm_local;
    gmtime_r(&local, &tm_local);
    return rtc_set_time(&tm_local);
}

/*
 * The virtual clock: what the //e's two clocks are a view of.  The DS3231 leads,
 * and each change of its seconds register re-bases this on that instant, so there
 * is no drift to speak of.  With no DS3231, or none set, this runs alone from
 * whatever the //e last set.  rtc_send_to_fpga seeds it before fpga_sync_task
 * starts, and from then on only that task touches it.
 */
static struct {
    bool    valid;
    time_t  sec;        /* wall-clock seconds at base_us */
    int64_t base_us;
    uint8_t dow;        /* 1-7 at sec: software's to set, so not derived from the date */
    bool    mode12;
} s_vc;

typedef struct { uint8_t seq; uint8_t bcd[8]; } rtc_wr_t;
static QueueHandle_t s_wr_queue;
static TaskHandle_t s_sync_task;
static uint8_t s_wr_ack;   /* the last write taken in: every send carries it */

void rtc_service_telemetry(const uint8_t *frame)
{
    static uint8_t seen;
    const uint8_t seq = frame[Q2E_TEL_OFF_RTC_WR_SEQ];
    if (!s_wr_queue || seq == seen || seq != frame[Q2E_TEL_OFF_RTC_WR_SEQ2]) return;
    seen = seq;
    rtc_wr_t wr = { .seq = seq };
    memcpy(wr.bcd, &frame[Q2E_TEL_OFF_RTC_TIME], sizeof(wr.bcd));
    xQueueOverwrite(s_wr_queue, &wr);
}

static bool bcd_ok(uint8_t v, uint8_t lo, uint8_t hi)
{
    return (v & 0x0F) <= 9 && (v >> 4) <= 9 && bcd2bin(v) >= lo && bcd2bin(v) <= hi;
}

/* Translate what the //e wrote (DS1216 register layout) into the virtual clock.
 * A real chip would store nonsense; the DS3231 is the record, so it is refused,
 * and the next send puts the right time back. */
static bool vc_take_write(const rtc_wr_t *wr, int64_t now_us)
{
    const uint8_t *b = wr->bcd;
    const bool mode12 = b[3] & 0x80;
    const uint8_t hr = mode12 ? b[3] & 0x1F : b[3] & 0x3F;
    const uint8_t dow = b[4] & 0x07;  /* OSC and RST (bits 5, 4): see PRD 8.3 */
    if (!bcd_ok(b[0], 0, 99) || !bcd_ok(b[1], 0, 59) || !bcd_ok(b[2], 0, 59) ||
        !(mode12 ? bcd_ok(hr, 1, 12) : bcd_ok(hr, 0, 23)) || dow < 1 ||
        !bcd_ok(b[5], 1, 31) || !bcd_ok(b[6], 1, 12) || !bcd_ok(b[7], 0, 99)) {
        ESP_LOGW(TAG, "The //e set an invalid time: refused");
        return false;
    }
    struct tm tm = {
        .tm_sec = bcd2bin(b[1]), .tm_min = bcd2bin(b[2]),
        .tm_hour = mode12 ? hour24(0x40 | (b[3] & 0x3F)) : bcd2bin(hr),
        .tm_mday = bcd2bin(b[5]), .tm_mon = bcd2bin(b[6]) - 1, .tm_year = bcd2bin(b[7]) + 100,
    };
    s_vc.sec = mktime(&tm);   /* TZ unset: wall clock in, wall clock out */
    s_vc.base_us = now_us - bcd2bin(b[0]) * 10000LL;
    s_vc.dow = dow;
    s_vc.mode12 = mode12;
    s_vc.valid = true;
    return true;
}

/* Floor division: C truncates toward zero, so a time set earlier than the base
 * made a -1 day difference round to 0 and the day-of-week lagged a whole day. */
static int64_t floor_div(int64_t a, int64_t b)
{
    int64_t q = a / b;
    if ((a % b) != 0 && ((a < 0) != (b < 0))) q--;
    return q;
}

/* Registers for a wall-clock second, in the DS3231's layout. */
static void vc_regs(time_t sec, uint8_t r[7])
{
    struct tm tm;
    gmtime_r(&sec, &tm);
    const int64_t days = floor_div((int64_t)sec, 86400) - floor_div((int64_t)s_vc.sec, 86400);  /* midnights since the base */
    const int dow0 = ((s_vc.dow - 1 + (int)(days % 7)) % 7 + 7) % 7;
    r[0] = bin2bcd((uint8_t)tm.tm_sec);
    r[1] = bin2bcd((uint8_t)tm.tm_min);
    r[2] = hour_reg((uint8_t)tm.tm_hour, s_vc.mode12);
    r[3] = (uint8_t)(dow0 + 1);
    r[4] = bin2bcd((uint8_t)tm.tm_mday);
    r[5] = bin2bcd((uint8_t)(tm.tm_mon + 1));
    r[6] = bin2bcd((uint8_t)((tm.tm_year + 1900) % 100));
}

/* The DS3231's hours in the No-Slot Clock's layout: only the 12-hour flag moves. */
static esp_err_t vc_send(time_t sec, uint8_t hundredths)
{
    uint8_t r[7];
    vc_regs(sec, r);
    const uint8_t pkt[10] = {
        Q2E_CMD_RTC_SYNC, bin2bcd(hundredths), r[0], r[1],
        (uint8_t)((r[2] & 0x3F) | ((r[2] & 0x40) ? 0x80 : 0)),
        r[3], r[4], r[5], r[6], s_wr_ack,
    };
    return a2_send_raw_packet(pkt, sizeof(pkt));
}

/* Read the DS3231 into the virtual clock, as of now. False if it has no valid time. */
static bool vc_from_ds3231(int64_t now_us)
{
    uint8_t status = 0, t[7];
    if (rtc_read(DS3231_REG_STATUS, &status, 1) != ESP_OK || (status & DS3231_STATUS_OSF) ||
        rtc_read(DS3231_REG_SECONDS, t, sizeof(t)) != ESP_OK) {
        return false;
    }
    struct tm tm = {
        .tm_sec = bcd2bin(t[0] & 0x7F), .tm_min = bcd2bin(t[1] & 0x7F), .tm_hour = hour24(t[2]),
        .tm_mday = bcd2bin(t[4] & 0x3F), .tm_mon = bcd2bin(t[5] & 0x1F) - 1,
        .tm_year = bcd2bin(t[6]) + 100,
    };
    s_vc.sec = mktime(&tm);
    s_vc.base_us = now_us;
    s_vc.dow = t[3] & 0x07;
    s_vc.mode12 = t[2] & 0x40;
    s_vc.valid = true;
    return true;
}

esp_err_t rtc_send_to_fpga(void)
{
    ESP_RETURN_ON_ERROR(rtc_bus_init(), TAG, "rtc bus");
    if (!vc_from_ds3231(esp_timer_get_time())) {
        ESP_LOGW(TAG, "RTC has no valid time (OSF set): the //e's clocks read zeros");
        return ESP_ERR_INVALID_STATE;
    }
    esp_err_t err = vc_send(s_vc.sec, 0);
    if (err == ESP_OK) {
        uint8_t r[7];
        vc_regs(s_vc.sec, r);
        ESP_LOGI(TAG, "No-Slot Clock sync (0x25): 20%02x-%02x-%02x (dow %u) %02x:%02x:%02x",
                 r[6], r[5], r[4], r[3], r[2], r[1], r[0]);
    }
    return err;
}

/* One tick a poll, so a second reaches the //e within about 10 ms of the DS3231's
 * edge, and the hundredths the FPGA counts from it are that close to true. */
static void fpga_sync_task(void *arg)
{
    uint8_t ds_sec = 0xFF, sec_reg;
    time_t sent = 0;
    bool ds_dirty = false;
    int read_fail = 0;
    for (;;) {
        vTaskDelay(1);
        const int64_t now = esp_timer_get_time();

        rtc_wr_t wr;
        if (xQueueReceive(s_wr_queue, &wr, 0) == pdTRUE) {
            s_wr_ack = wr.seq;
            if (vc_take_write(&wr, now)) ds_dirty = true;
            sent = 0;   /* send straight away: the ack lets the FPGA hear us again */
        }

        /* A write waits for its next whole second to reach the DS3231: writing the
         * seconds register restarts the chip's countdown, so its edges then line up
         * with the hundredths the //e set. */
        if (s_ready && !ds_dirty) {
            if (rtc_read(DS3231_REG_SECONDS, &sec_reg, 1) == ESP_OK) {
                read_fail = 0;
                if (sec_reg != ds_sec) {
                    ds_sec = sec_reg;
                    vc_from_ds3231(now);
                }
            } else if (++read_fail >= 10) {
                /* A flaky or absent RTC burned the full I2C timeout on every 10 ms
                 * tick, saturating the shared bus.  Back off and try again. */
                read_fail = 0;
                vTaskDelay(pdMS_TO_TICKS(190));
            }
        }
        if (!s_vc.valid) continue;

        const int64_t elapsed = now - s_vc.base_us;
        const time_t sec = s_vc.sec + (time_t)(elapsed / 1000000);
        if (ds_dirty && sent != 0 && sec != sent) {
            uint8_t r[7];
            vc_regs(sec, r);
            if (s_ready && rtc_write(DS3231_REG_SECONDS, r, sizeof(r)) == ESP_OK) {
                uint8_t status = 0;
                if (rtc_read(DS3231_REG_STATUS, &status, 1) == ESP_OK) {
                    status &= (uint8_t)~DS3231_STATUS_OSF;
                    rtc_write(DS3231_REG_STATUS, &status, 1);
                }
                ds_sec = r[0];
            }
            ds_dirty = false;
            /* Rebase on this second, so the DS3231 and the virtual clock start level. */
            s_vc.dow = r[3];
            s_vc.sec = sec;
            s_vc.base_us = now;
            sent = 0;
        }
        if (sec != sent || sent == 0) {
            const time_t now_sec = s_vc.sec + (time_t)((now - s_vc.base_us) / 1000000);
            const uint8_t hs = (uint8_t)(((now - s_vc.base_us) % 1000000) / 10000);
            /* A send that fails (queue full during an upload) retries next tick. */
            if (vc_send(now_sec, hs) == ESP_OK) sent = now_sec;
        }
    }
}

void rtc_fpga_sync_start(void)
{
    if (s_sync_task) return;                 /* a second a2_disk_boot leaked the old queue */
    if (rtc_bus_init() != ESP_OK) {
        ESP_LOGW(TAG, "No RTC: the //e's clocks keep only what it sets, until power-off");
    }
    s_wr_queue = xQueueCreate(1, sizeof(rtc_wr_t));
    if (!s_wr_queue) {
        ESP_LOGE(TAG, "No memory for the RTC write queue");
        return;
    }
    if (xTaskCreate(fpga_sync_task, "rtc_fpga_sync", 3072, NULL, 2, &s_sync_task) != pdPASS) {
        ESP_LOGE(TAG, "Could not start the RTC sync task");
        vQueueDelete(s_wr_queue);
        s_wr_queue = NULL;
        s_sync_task = NULL;
    }
}
