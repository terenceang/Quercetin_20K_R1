/*
 * rtc_test - DS3231MZ RTC bring-up test on the shared I2C bus (PRD 3.3, 13).
 *
 * U_RTC: DS3231MZ, address 0x68, backup battery on J_RTC_BAT. SDA/SCL on
 * GPIO 1/2 with the board's 4.7 kohm pull-up pair (internal pull-ups are
 * only a backup). The test verifies ACK, decodes the time registers, checks
 * the oscillator-stop flag, proves the clock ticks, and reads the built-in
 * temperature sensor.
 */
#pragma once

#include "esp_err.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * @brief Probe the RTC and run the bring-up checks. ESP_OK = full pass.
 */
esp_err_t rtc_test_run(void);

/**
 * @brief Write the DS3231 from the current system time (set by SNTP).
 *
 * @param tz_offset_hours timezone offset applied to the UTC system time
 *        before writing (the RTC stores plain wall-clock time)
 * @return ESP_OK on success
 */
#include <time.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

esp_err_t rtc_program_from_system_time(int32_t tz_offset_hours);
esp_err_t rtc_get_info(char *dt_buf, size_t dt_len, float *temp_c, bool *osf);
esp_err_t rtc_set_time(const struct tm *timeinfo);
esp_err_t rtc_sync_from_epoch(time_t epoch, int32_t tz_offset_hours);

/**
 * @brief Send the DS3231's time to the FPGA once (PRD 8.5).
 *
 * Call this before releasing the 65C02 (a2_disk_boot), so the first read finds the
 * time.  Sends nothing, and returns an error, when the RTC is absent or its
 * oscillator-stop flag says the time is not valid.
 */
esp_err_t rtc_send_to_fpga(void);

/**
 * @brief Start the virtual clock behind the //e's two clocks (PRD 8.5).
 *
 * It follows the DS3231 and sends the FPGA each second; a time the //e sets comes
 * back through rtc_service_telemetry and is translated and written to the DS3231.
 */
void rtc_fpga_sync_start(void);

/**
 * @brief Give the clock each telemetry frame, to spot a time the //e set.
 */
void rtc_service_telemetry(const uint8_t *frame);

#ifdef __cplusplus
}
#endif
