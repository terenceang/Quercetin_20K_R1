/*
 * wifi_ntp - Wi-Fi station join + SNTP time sync for bring-up (PRD FR6.4:
 * cyan while joining). Runs in its own task so the heavy Wi-Fi calls never
 * touch app_main's stack; the wrapper blocks until the sequence finishes.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "esp_err.h"
#include "esp_wifi.h"

#ifdef __cplusplus
extern "C" {
#endif

/**
 * @brief Join the configured Wi-Fi network (3 tries x 8 s), then wait for an
 *        SNTP sync (3 servers, 3 tries x 10 s). Blocks until both stages conclude.
 *
 * @param[out] time_synced true when the system clock was set from NTP
 * @return ESP_OK if the station associated and got an IP (regardless of the
 *         SNTP outcome; check time_synced), error code otherwise.
 */
/** Try a network: saved once it gives an address, else back to the saved one, and wifi_ntp_error()
 *  says why.  ESP_ERR_INVALID_ARG for an SSID or password that can't be right. */
esp_err_t wifi_set_credentials(const char *ssid, const char *password);
const char *wifi_ntp_state(void);        /* "connected", "connecting" or "off" */
const char *wifi_ntp_error(void);        /* why the last new network failed, or "" */
/** Why the boot's join failed, in a few words for the splash. */
void wifi_ntp_join_why(char *buf, size_t n);
void wifi_ntp_saved_ssid(char ssid[33]);
/** The fallback AP's per-unit WPA2 passphrase ("" before the Wi-Fi task runs). */
const char *wifi_ntp_ap_pass(void);
void wifi_ntp_disconnect(void);          /* stays off until reconnect or a restart */
void wifi_ntp_reconnect(void);           /* the saved network */
/** Networks in range; *count is the room in aps, then how many there are. */
esp_err_t wifi_ntp_scan(wifi_ap_record_t *aps, uint16_t *count);

/** The station link as the API and console both report it: false = no address.
 *  ip gets the dotted address (or "0.0.0.0"); ssid/rssi may be NULL. */
bool wifi_ntp_link_info(char ip[32], char ssid[33], int *rssi);

esp_err_t wifi_ntp_run(bool *time_synced);

/** The same sequence in three steps, so other work can run alongside it. */
esp_err_t wifi_ntp_start(void);

/** Block until the join concludes. @return ESP_OK if the station got an IP. */
esp_err_t wifi_ntp_wait_join(void);

/** Wait up to ms for the sequence to conclude. @return true if the clock is set from NTP. */
bool wifi_ntp_wait_sync(uint32_t ms);

/** Block until the whole sequence concludes; same results as wifi_ntp_run(). */
esp_err_t wifi_ntp_wait_done(bool *time_synced);

bool wifi_ntp_is_synced(void);
const char *wifi_ntp_get_server(void);
esp_err_t wifi_ntp_sync_now(const char *server);

#ifdef __cplusplus
}
#endif
