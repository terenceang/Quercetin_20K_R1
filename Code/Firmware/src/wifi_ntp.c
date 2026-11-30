/*
 * wifi_ntp - Wi-Fi station join + SNTP time sync (bring-up path).
 */
#include "wifi_ntp.h"

#include <stdio.h>
#include <string.h>

#include "esp_event.h"
#include "esp_timer.h"
#include "esp_log.h"
#include "esp_netif.h"
#include "esp_netif_sntp.h"
#include "esp_sntp.h"
#include "esp_wifi.h"
#include "nvs_flash.h"
#include "freertos/FreeRTOS.h"
#include "freertos/event_groups.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "lwip/sockets.h"
#include "mdns.h"

#include "wifi_creds.h"
#include "copper_defaults.h"
#include "board_cfg.h"
#include "a2_disk.h"

static const char *TAG = "copper_wifi";

#define WIFI_JOIN_TRY_MS 8000  /* x JOIN_TRIES */
#define SNTP_TRY_MS      10000 /* x SNTP_TRIES */

#define EV_GOT_IP BIT0
#define EV_DISC   BIT1

static EventGroupHandle_t s_events;
static SemaphoreHandle_t s_done;

static SemaphoreHandle_t s_joined;
static esp_err_t s_join_result;
static volatile esp_err_t s_result;
static volatile bool s_time_synced;

/* ---- staying on a network ----
 * A new network goes in NVS only once it has given an address, so a wrong password can't lose the
 * one that works: after 3 failures the board goes back to the saved one and says why.  All the
 * work that would drop the link runs here, after a delay, so the request's answer gets out first. */
#define JOIN_TRIES 3
#define SNTP_TRIES 3

static esp_timer_handle_t s_timer;
static bool s_auto;                 /* the boot's own join loop is over: events drive joining */
static volatile bool s_off;         /* Disconnect: stay off until asked or restarted */
static volatile bool s_connected;
static volatile int  s_last_reason;  /* the last disconnect's reason, for the boot splash */
static volatile bool s_associated;   /* joined the network (with or without an address) */
static volatile bool s_go_off, s_go_saved, s_save;
static char s_error[96];
static bool s_ap_up;                /* the board's own access point is on */
static bool s_dns_running;          /* captive portal DNS responder active while AP is up */
static bool s_task_running;         /* the Wi-Fi task owns the semaphores */

static char s_ap_pass[32] = "";

const char *wifi_ntp_ap_pass(void)
{
    return s_ap_up ? s_ap_pass : "";
}
static struct {
    bool active, started;
    int tries;
    bool bad_pass;
    char ssid[33], pass[65];
} s_new;
static portMUX_TYPE s_cred_mux = portMUX_INITIALIZER_UNLOCKED;

static void sta_config(wifi_config_t *sta, const char *ssid, const char *pass)
{
    memset(sta, 0, sizeof *sta);
    /* An SSID is a byte string, not a C string: 32 bytes is legal and was being
     * cut to 31, so a 32-character network could never associate. */
    const size_t slen = strnlen(ssid, 32);
    memcpy(sta->sta.ssid, ssid, slen);
    strncpy((char *)sta->sta.password, pass, sizeof(sta->sta.password) - 1);
    sta->sta.scan_method = WIFI_ALL_CHANNEL_SCAN;
    sta->sta.sort_method = WIFI_CONNECT_AP_BY_SIGNAL;
    sta->sta.threshold.rssi = -80;
    sta->sta.threshold.authmode = pass[0] ? WIFI_AUTH_WPA2_PSK : WIFI_AUTH_OPEN;
    sta->sta.pmf_cfg.capable = true;
    sta->sta.pmf_cfg.required = false;
}

/* The network in NVS, else the one built in from .env. */
static void saved_network(char *ssid, char *pass)
{
    size_t slen = 33, plen = 65;
    ssid[0] = pass[0] = '\0';
    nvs_handle_t nvs_h;
    if (nvs_open("wifi", NVS_READONLY, &nvs_h) == ESP_OK) {
        nvs_get_str(nvs_h, "ssid", ssid, &slen);
        nvs_get_str(nvs_h, "pass", pass, &plen);
        nvs_close(nvs_h);
    }
    if (!ssid[0]) {
        /* snprintf always terminates: strncpy(ssid, WIFI_SSID, 32) left byte 32
         * of a 33-byte caller buffer uninitialised, and it was then read as a
         * string by the log and by esp_wifi_set_config(). */
        snprintf(ssid, 33, "%s", WIFI_SSID);
        snprintf(pass, 65, "%s", WIFI_PASS);
    }
}

static void join(const char *ssid, const char *pass)
{
    wifi_config_t sta;
    sta_config(&sta, ssid, pass);
    esp_wifi_disconnect();
    if (esp_wifi_set_config(WIFI_IF_STA, &sta) == ESP_OK) esp_wifi_connect();
}

static void later(uint32_t ms)
{
    if (!s_timer) return;
    esp_timer_stop(s_timer);
    esp_timer_start_once(s_timer, (uint64_t)ms * 1000);
}

static void on_timer(void *arg)
{
    enum { ACT_NONE, ACT_SAVE, ACT_GO_OFF, ACT_GO_SAVED, ACT_JOIN_NEW, ACT_RECONNECT } act = ACT_NONE;
    char ssid[33] = "", pass[65] = "";

    portENTER_CRITICAL(&s_cred_mux);
    if (s_save) {
        s_save = false;
        memcpy(ssid, s_new.ssid, sizeof ssid);
        memcpy(pass, s_new.pass, sizeof pass);
        memset(&s_new, 0, sizeof s_new);
        act = ACT_SAVE;
    } else if (s_go_off) {
        s_go_off = false;
        act = ACT_GO_OFF;
    } else if (s_off) {
        act = ACT_NONE;
    } else if (s_go_saved) {
        s_go_saved = false;
        act = ACT_GO_SAVED;
    } else if (s_new.active && !s_new.started) {
        s_new.started = true;
        memcpy(ssid, s_new.ssid, sizeof ssid);
        memcpy(pass, s_new.pass, sizeof pass);
        act = ACT_JOIN_NEW;
    } else {
        act = ACT_RECONNECT;
    }
    portEXIT_CRITICAL(&s_cred_mux);

    switch (act) {
    case ACT_SAVE: {
        nvs_handle_t nvs_h;
        if (nvs_open("wifi", NVS_READWRITE, &nvs_h) == ESP_OK) {
            nvs_set_str(nvs_h, "ssid", ssid);
            if (pass[0]) nvs_set_str(nvs_h, "pass", pass);
            else nvs_erase_key(nvs_h, "pass");
            nvs_commit(nvs_h);
            nvs_close(nvs_h);
        }
        ESP_LOGI(TAG, "Wi-Fi network saved");
        break;
    }
    case ACT_GO_OFF:
        esp_wifi_disconnect();
        break;
    case ACT_GO_SAVED:
        saved_network(ssid, pass);
        ESP_LOGI(TAG, "Joining the saved network \"%s\"", ssid);
        join(ssid, pass);
        break;
    case ACT_JOIN_NEW:
        ESP_LOGI(TAG, "Joining \"%s\"", ssid);
        join(ssid, pass);
        break;
    case ACT_RECONNECT:
        esp_wifi_connect();
        break;
    case ACT_NONE:
    default:
        break;
    }
    memset(pass, 0, sizeof pass);
}

static bool is_bad_pass(int reason)
{
    return reason == WIFI_REASON_4WAY_HANDSHAKE_TIMEOUT || reason == WIFI_REASON_AUTH_FAIL
        || reason == WIFI_REASON_HANDSHAKE_TIMEOUT;
}

static const char *join_failure(int reason)
{
    /* A wrong password shows on some tries and not on others, so any try counts. */
    if (s_new.bad_pass) return "probably the wrong password";
    if (reason == WIFI_REASON_NO_AP_FOUND || (reason >= 210 && reason <= 212)) /* no compatible AP */
        return "network not found or out of range";
    return "the network refused it";
}

static void on_got_ip(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    s_connected = true;
    xEventGroupSetBits(s_events, EV_GOT_IP);
    bool save = false;
    portENTER_CRITICAL(&s_cred_mux);
    if (s_new.active && s_new.started) {
        s_new.active = false;
        s_error[0] = '\0';
        s_save = true;
        save = true;
    }
    portEXIT_CRITICAL(&s_cred_mux);
    if (save) later(1);
}

static void on_sta_disconnected(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    wifi_event_sta_disconnected_t *ev = (wifi_event_sta_disconnected_t *)data;
    const int reason = ev ? ev->reason : -1;
    s_connected = false;
    if (reason != WIFI_REASON_ASSOC_LEAVE) {   /* our own leaving would hide the real reason */
        s_last_reason = reason;
        s_associated  = false;
    }
    ESP_LOGW(TAG, "STA disconnected, reason=%d", reason);
    xEventGroupSetBits(s_events, EV_DISC);
    /* Our own leaving: whoever left joins next, or means to stay off. */
    if (!s_auto || s_off || reason == WIFI_REASON_ASSOC_LEAVE) return;

    uint32_t delay_ms = 0;
    portENTER_CRITICAL(&s_cred_mux);
    if (!s_off) {
        if (s_new.active && s_new.started) {
            if (is_bad_pass(reason)) s_new.bad_pass = true;
            if (++s_new.tries >= JOIN_TRIES) {
                snprintf(s_error, sizeof s_error, "Couldn't join \"%s\": %s", s_new.ssid, join_failure(reason));
                memset(&s_new, 0, sizeof s_new);
                s_go_saved = true;
                delay_ms = 1000;
            } else {
                delay_ms = 2000;
            }
        } else if (!s_new.active) {
            delay_ms = 5000; /* the router went away: keep trying */
        }
    }
    portEXIT_CRITICAL(&s_cred_mux);
    if (delay_ms) later(delay_ms);
}

static void on_sta_connected(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    s_associated = true;
}

void wifi_ntp_join_why(char *buf, size_t n)
{
    char ssid[33], pass[65];
    saved_network(ssid, pass);
    if (!ssid[0])                                  snprintf(buf, n, "No network set up");
    else if (s_associated && !s_connected)         snprintf(buf, n, "No IP address (DHCP)");
    else if (is_bad_pass(s_last_reason))           snprintf(buf, n, "Wrong password?");
    else if (s_last_reason == WIFI_REASON_NO_AP_FOUND || (s_last_reason >= 210 && s_last_reason <= 212))
                                                   snprintf(buf, n, "Not found: %.9s", ssid);
    else                                           snprintf(buf, n, "Refused (reason %d)", s_last_reason);
}

const char *wifi_ntp_state(void)
{
    /* "off" first: s_connected is only cleared by the disconnect event, so a
     * board told to leave the network used to report "connected". */
    portENTER_CRITICAL(&s_cred_mux);
    const bool off = s_off;
    const bool active = s_new.active;
    portEXIT_CRITICAL(&s_cred_mux);
    if (off) return "off";
    return s_connected && !active ? "connected" : "connecting";
}

const char *wifi_ntp_error(void)
{
    return s_error;
}

void wifi_ntp_saved_ssid(char ssid[33])
{
    char pass[65];
    saved_network(ssid, pass);
    memset(pass, 0, sizeof pass);
}

void wifi_ntp_disconnect(void)
{
    portENTER_CRITICAL(&s_cred_mux);
    s_off = true;
    s_error[0] = '\0';
    s_go_off = true;
    s_save = false;
    memset(&s_new, 0, sizeof s_new);
    portEXIT_CRITICAL(&s_cred_mux);
    later(300);
}

void wifi_ntp_reconnect(void)
{
    portENTER_CRITICAL(&s_cred_mux);
    s_off = false;
    s_error[0] = '\0';
    s_save = false;
    memset(&s_new, 0, sizeof s_new);
    s_go_saved = true;
    portEXIT_CRITICAL(&s_cred_mux);
    later(300);
}

esp_err_t wifi_ntp_scan(wifi_ap_record_t *aps, uint16_t *count)
{
    wifi_scan_config_t cfg = { .show_hidden = false };
    /* A scan is legal while associated; the driver only refuses while a connect
     * is in flight.  Retry briefly: disconnecting here tore down the very link
     * the request had arrived on, so the answer could never be delivered. */
    esp_err_t err = ESP_ERR_WIFI_STATE;
    for (int i = 0; i < 10 && err == ESP_ERR_WIFI_STATE; i++) {
        err = esp_wifi_scan_start(&cfg, true);
        if (err == ESP_ERR_WIFI_STATE) vTaskDelay(pdMS_TO_TICKS(200));
    }
    if (err != ESP_OK) return err;
    uint16_t found = 0;
    esp_wifi_scan_get_ap_num(&found);
    if (found < *count) *count = found;
    return esp_wifi_scan_get_ap_records(count, aps);
}

/* Scan first: distinguishes "AP invisible / channel issue" from "auth
 * rejected" before we try to join. */
static void scan_and_report(void)
{
    wifi_scan_config_t scan = { .show_hidden = true };
    if (esp_wifi_scan_start(&scan, true) != ESP_OK) {
        ESP_LOGW(TAG, "scan failed");
        return;
    }
    uint16_t n = 0;
    esp_wifi_scan_get_ap_num(&n);
    ESP_LOGI(TAG, "scan: %u AP(s) visible", n);
    wifi_ap_record_t *recs = calloc(n ? n : 1, sizeof(wifi_ap_record_t));
    if (recs == NULL) {
        return;
    }
    uint16_t got = n;
    esp_wifi_scan_get_ap_records(&got, recs);
    bool found = false;
    for (int i = 0; i < got; i++) {
        bool is_target = strcmp((char *)recs[i].ssid, WIFI_SSID) == 0;
        if (is_target || i < 8) {
            ESP_LOGI(TAG, "  %02d \"%s\" ch=%d rssi=%d auth=%d%s",
                     i, (char *)recs[i].ssid, recs[i].primary,
                     recs[i].rssi, recs[i].authmode,
                     is_target ? "  <-- TARGET" : "");
        }
        if (is_target) {
            found = true;
        }
    }
    if (!found) {
        ESP_LOGE(TAG, "Target SSID \"%s\" NOT visible in scan", WIFI_SSID);
    }
    free(recs);
}

/* The board's own access point, only once it could not join a network: its
 * passphrase is the board's code (board_cfg_token), shown on the boot splash
 * with a join QR, so a phone on it reaches the Web UI with no typing
 * (a2_web_input.c lets it in).  Stays up until the next boot. */
/* Minimal captive-portal DNS responder (UDP port 53): answers every A-record
 * query with 192.168.4.1 while the setup SoftAP is active so iOS/Android/Windows
 * automatically pop open http://192.168.4.1/ upon joining Apple2e-Q20K. */
static void captive_dns_task(void *arg)
{
    int sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (sock < 0) {
        s_dns_running = false;
        vTaskDelete(NULL);
        return;
    }
    struct timeval tv = { .tv_sec = 1, .tv_usec = 0 };
    setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    struct sockaddr_in addr = {
        .sin_family = AF_INET,
        .sin_port = htons(53),
        .sin_addr.s_addr = htonl(INADDR_ANY),
    };
    if (bind(sock, (struct sockaddr *)&addr, sizeof addr) < 0) {
        close(sock);
        s_dns_running = false;
        vTaskDelete(NULL);
        return;
    }

    uint8_t buf[512];
    while (s_ap_up) {
        struct sockaddr_in from;
        socklen_t from_len = sizeof from;
        int n = recvfrom(sock, buf, sizeof buf - 16, 0, (struct sockaddr *)&from, &from_len);
        if (n < 12 || (buf[2] & 0x80)) continue;  /* ignore timeouts & non-queries */
        /* Skip question section (QNAME + QTYPE + QCLASS) to append answer cleanly. */
        int pos = 12;
        while (pos < n && buf[pos] != 0) {
            if ((buf[pos] & 0xC0) == 0xC0) { pos += 2; break; }
            pos += 1 + buf[pos];
        }
        if (pos < n && buf[pos] == 0) pos++;
        pos += 4; /* QTYPE + QCLASS */
        if (pos > n || pos + 16 > (int)sizeof buf) continue;

        buf[2] = 0x81; buf[3] = 0x80;             /* standard response, no error */
        buf[6] = 0x00; buf[7] = 0x01;             /* ANCOUNT = 1 */
        buf[8] = 0x00; buf[9] = 0x00;             /* NSCOUNT = 0 */
        buf[10] = 0x00; buf[11] = 0x00;           /* ARCOUNT = 0 */
        uint8_t ans[16] = {
            0xC0, 0x0C,                           /* name pointer to offset 12 */
            0x00, 0x01,                           /* TYPE A */
            0x00, 0x01,                           /* CLASS IN */
            0x00, 0x00, 0x00, 0x3C,               /* TTL 60 s */
            0x00, 0x04,                           /* RDLENGTH 4 */
            0, 0, 0, 0
        };
        const uint32_t ap_ip = ipaddr_addr(COPPER_AP_IP);
        memcpy(ans + 12, &ap_ip, 4);
        memcpy(buf + pos, ans, sizeof ans);
        sendto(sock, buf, pos + sizeof ans, 0, (struct sockaddr *)&from, from_len);
    }
    close(sock);
    s_dns_running = false;
    vTaskDelete(NULL);
}

static void ap_up(void)
{
    if (s_ap_up) return;
    wifi_config_t ap = {
        .ap = {
            .ssid = COPPER_AP_SSID,
            .ssid_len = strlen(COPPER_AP_SSID),
            .channel = 1,
            .max_connection = 4,
            .authmode = WIFI_AUTH_WPA2_PSK,
            .beacon_interval = 100,
            .pmf_cfg = {
                .capable = true,
                .required = false,
            },
        },
    };
    if (strlen(board_cfg_token()) >= 8) {
        snprintf(s_ap_pass, sizeof s_ap_pass, "%s", board_cfg_token());
    } else {
        snprintf(s_ap_pass, sizeof s_ap_pass, "q2e_%s_20k", board_cfg_token());
    }
    snprintf((char *)ap.ap.password, sizeof ap.ap.password, "%s", s_ap_pass);
    if (esp_wifi_set_mode(WIFI_MODE_APSTA) == ESP_OK && esp_wifi_set_config(WIFI_IF_AP, &ap) == ESP_OK) {
        s_ap_up = true;
        if (!s_dns_running) {
            s_dns_running = true;
            if (xTaskCreate(captive_dns_task, "captive_dns", 3072, NULL, 3, NULL) != pdPASS) {
                s_dns_running = false;
            }
        }
        ESP_LOGI(TAG, "Access point \"%s\" up (WPA2, pass=\"%s\", ip=%s, captive portal active)",
                 COPPER_AP_SSID, s_ap_pass, COPPER_AP_IP);
    } else {
        ESP_LOGE(TAG, "Access point did not start");
    }
}

static void mdns_start_once(void)
{
    static bool started = false;
    if (started) return;
    if (mdns_init() != ESP_OK) {
        ESP_LOGW(TAG, "mDNS init failed");
        return;
    }
    mdns_hostname_set(COPPER_MDNS_HOSTNAME);
    mdns_instance_name_set("Quercetin //e 20K");
    mdns_service_add("Quercetin //e Web UI", "_http", "_tcp", 80, NULL, 0);
    started = true;
    ESP_LOGI(TAG, "mDNS active: http://%s.local/", COPPER_MDNS_HOSTNAME);
}

static void wifi_ntp_task(void *arg)
{
    s_result = ESP_FAIL;
    s_time_synced = false;

    /* Wi-Fi persistence lands in NVS; init it here (first boot may need an
     * erase). */
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_ERROR_CHECK(nvs_flash_erase());
        ESP_ERROR_CHECK(nvs_flash_init());
    }

    ESP_ERROR_CHECK(esp_netif_init());
    ESP_ERROR_CHECK(esp_event_loop_create_default());
    esp_netif_create_default_wifi_sta();
    esp_netif_create_default_wifi_ap();
    ESP_ERROR_CHECK(esp_event_handler_register(IP_EVENT, IP_EVENT_STA_GOT_IP,
                                               on_got_ip, NULL));
    ESP_ERROR_CHECK(esp_event_handler_register(WIFI_EVENT, WIFI_EVENT_STA_DISCONNECTED,
                                               on_sta_disconnected, NULL));
    ESP_ERROR_CHECK(esp_event_handler_register(WIFI_EVENT, WIFI_EVENT_STA_CONNECTED,
                                               on_sta_connected, NULL));

    wifi_init_config_t wcfg = WIFI_INIT_CONFIG_DEFAULT();
    ESP_ERROR_CHECK(esp_wifi_init(&wcfg));

    const esp_timer_create_args_t timer_args = { .callback = on_timer, .name = "wifi" };
    ESP_ERROR_CHECK(esp_timer_create(&timer_args, &s_timer));

    char ssid[33], pass[65];
    saved_network(ssid, pass);
    wifi_config_t sta;
    sta_config(&sta, ssid, pass);

    /* Station only: the access point is raised by ap_up() when the join fails. */
    ESP_ERROR_CHECK(esp_wifi_set_mode(WIFI_MODE_STA));
    ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_STA, &sta));
    ESP_ERROR_CHECK(esp_wifi_start());
    /* Board is USB/mains-powered; disable modem sleep to avoid beacon-interval latency spikes. */
    esp_wifi_set_ps(WIFI_PS_NONE);
    mdns_start_once();
    scan_and_report();

    /* Association on a mesh can be refused transiently (band steering):
     * retry. */
    esp_err_t join_err = ESP_ERR_TIMEOUT;
    for (int attempt = 1; attempt <= JOIN_TRIES && ssid[0]; attempt++) {   /* no network: straight to the AP */
        ESP_LOGI(TAG, "Joining \"%s\" (attempt %d/%d) ...", ssid, attempt, JOIN_TRIES);
        xEventGroupClearBits(s_events, EV_GOT_IP | EV_DISC);
        /* Not ESP_ERROR_CHECK: the driver refuses a connect that follows a
         * disconnect still in flight, and panicking there boot-looped the board
         * on exactly the wrong-password case this retry loop exists for. */
        const esp_err_t ce = esp_wifi_connect();
        if (ce != ESP_OK) ESP_LOGW(TAG, "esp_wifi_connect: %s", esp_err_to_name(ce));
        EventBits_t bits = xEventGroupWaitBits(s_events, EV_GOT_IP | EV_DISC,
                                               pdFALSE, pdFALSE,
                                               pdMS_TO_TICKS(WIFI_JOIN_TRY_MS));
        if (bits & EV_GOT_IP) {
            join_err = ESP_OK;
            break;
        }
        esp_wifi_disconnect();
        vTaskDelay(pdMS_TO_TICKS(1000));
    }
    s_auto = true; /* from here the events keep it on the network */
    if (join_err != ESP_OK) {
        ESP_LOGE(TAG, "Join failed after %d attempts", JOIN_TRIES);
        ap_up();
        if (a2_disk_splash_on()) {
            char note[40];
            wifi_ntp_join_why(note, sizeof note);
            a2_disk_splash_wifi(false);
            a2_disk_splash_note(1, note);
            a2_disk_splash_ap(COPPER_AP_SSID, wifi_ntp_ap_pass(), COPPER_AP_IP);
        }
        if (ssid[0]) later(5000);
        s_result = ESP_ERR_TIMEOUT;
        s_join_result = ESP_ERR_TIMEOUT;
        s_task_running = false;
        xSemaphoreGive(s_joined);
        xSemaphoreGive(s_done);
        vTaskDelete(NULL);
        return;
    }

    esp_netif_ip_info_t ip;
    esp_netif_get_ip_info(esp_netif_get_handle_from_ifkey("WIFI_STA_DEF"), &ip);
    ESP_LOGI(TAG, "Wi-Fi connected: " IPSTR, IP2STR(&ip.ip));
    s_join_result = ESP_OK;
    xSemaphoreGive(s_joined);

    /* Display QR code and Wi-Fi ready status immediately, before NTP synchronization */
    if (a2_disk_splash_on()) {
        char ip_str[32], ssid_str[33];
        esp_ip4addr_ntoa(&ip.ip, ip_str, sizeof(ip_str));
        a2_disk_splash_wifi(true);
        if (wifi_ntp_link_info(NULL, ssid_str, NULL)) {
            a2_disk_splash_note(1, ssid_str);
        }
        a2_disk_splash_ip(ip_str);
    }

    /* SNTP: system time is set automatically on sync; keep the service
     * running afterwards so the clock stays corrected. */
    /* Three servers (CONFIG_LWIP_SNTP_MAX_SERVERS=3) and three tries: one
     * slow pool reply must not fail the test. */
    esp_sntp_config_t sntp = ESP_NETIF_SNTP_DEFAULT_CONFIG_MULTIPLE(3,
        ESP_SNTP_SERVER_LIST(NTP_SERVER, "time.google.com", "time.cloudflare.com"));
    sntp.start = true;
    sntp.wait_for_sync = true;
    /* INVALID_STATE means SNTP is already up (a second run): that is fine, and
     * panicking on it rebooted the board. */
    const esp_err_t se = esp_netif_sntp_init(&sntp);
    if (se != ESP_OK && se != ESP_ERR_INVALID_STATE) {
        ESP_LOGE(TAG, "esp_netif_sntp_init: %s", esp_err_to_name(se));
    }
    for (int attempt = 1; attempt <= SNTP_TRIES && !s_time_synced; attempt++) {
        ESP_LOGI(TAG, "Waiting for NTP sync (attempt %d/%d) ...", attempt, SNTP_TRIES);
        if (esp_netif_sntp_sync_wait(pdMS_TO_TICKS(SNTP_TRY_MS)) == ESP_OK) {
            s_time_synced = true;
        } else if (attempt < SNTP_TRIES) {
            esp_sntp_restart();
        }
    }
    if (!s_time_synced) {
        ESP_LOGW(TAG, "NTP sync failed after %d attempts", SNTP_TRIES);
    }
    s_result = ESP_OK; /* Wi-Fi is fine; caller checks time_synced */

    s_task_running = false;
    xSemaphoreGive(s_done);
    vTaskDelete(NULL);
}

/* Boot must not be able to wait for ever on the radio: a driver stuck in a
 * blocking scan or a handshake that never times out used to stop app_main here,
 * with the LED still cyan and no web server. */
#define WIFI_JOIN_DEADLINE_MS  45000
#define WIFI_DONE_DEADLINE_MS 120000

esp_err_t wifi_ntp_start(void)
{
    if (s_task_running) return ESP_ERR_INVALID_STATE;   /* would leak the semaphores and hang */
    s_task_running = true;
    if (s_events == NULL) {
        s_events = xEventGroupCreate();
    }
    s_done = xSemaphoreCreateBinary();
    s_joined = xSemaphoreCreateBinary();
    s_join_result = ESP_FAIL;
    if (xTaskCreate(wifi_ntp_task, "wifi_ntp", 8192, NULL, 4, NULL) != pdPASS) {
        s_task_running = false;
        s_result = ESP_FAIL;
        xSemaphoreGive(s_joined);
        xSemaphoreGive(s_done);
        return ESP_FAIL;
    }
    return ESP_OK;
}

esp_err_t wifi_ntp_wait_join(void)
{
    if (!s_joined) return ESP_ERR_INVALID_STATE;
    if (xSemaphoreTake(s_joined, pdMS_TO_TICKS(WIFI_JOIN_DEADLINE_MS)) != pdTRUE) {
        ESP_LOGE(TAG, "Wi-Fi join did not report within %d s: booting without it",
                 WIFI_JOIN_DEADLINE_MS / 1000);
        return ESP_ERR_TIMEOUT;
    }
    xSemaphoreGive(s_joined);   /* wifi_ntp_run and repeat callers see it too */
    return s_join_result;
}

bool wifi_ntp_wait_sync(uint32_t ms)
{
    if (!s_done) return false;
    if (xSemaphoreTake(s_done, pdMS_TO_TICKS(ms)) != pdTRUE) {
        return false;
    }
    xSemaphoreGive(s_done);     /* wifi_ntp_wait_done still follows */
    return s_time_synced;
}

esp_err_t wifi_ntp_wait_done(bool *time_synced)
{
    if (time_synced) *time_synced = false;
    if (!s_done) return ESP_ERR_INVALID_STATE;
    if (xSemaphoreTake(s_done, pdMS_TO_TICKS(WIFI_DONE_DEADLINE_MS)) != pdTRUE) {
        ESP_LOGW(TAG, "Wi-Fi task did not finish within %d s", WIFI_DONE_DEADLINE_MS / 1000);
        return ESP_ERR_TIMEOUT;
    }
    vSemaphoreDelete(s_done);
    vSemaphoreDelete(s_joined);
    s_done = s_joined = NULL;
    if (time_synced) *time_synced = s_time_synced;
    return s_result;
}

esp_err_t wifi_ntp_run(bool *time_synced)
{
    if (time_synced) *time_synced = false;
    esp_err_t err = wifi_ntp_start();
    if (err != ESP_OK) return err;
    return wifi_ntp_wait_done(time_synced);
}


esp_err_t wifi_set_credentials(const char *ssid, const char *password)
{
    if (!ssid || !ssid[0] || strlen(ssid) > 32) return ESP_ERR_INVALID_ARG;
    if (!password) password = "";
    if (password[0] && (strlen(password) < 8 || strlen(password) > 63)) return ESP_ERR_INVALID_ARG;
    if (!s_timer) return ESP_ERR_INVALID_STATE;

    esp_timer_stop(s_timer);
    portENTER_CRITICAL(&s_cred_mux);
    memset(&s_new, 0, sizeof s_new);
    strcpy(s_new.ssid, ssid);
    strcpy(s_new.pass, password);
    s_new.active = true;
    s_save = false;
    s_go_off = false;
    s_go_saved = false;
    s_off = false;
    s_error[0] = '\0';
    portEXIT_CRITICAL(&s_cred_mux);
    later(300);
    return ESP_OK;
}

static char s_ntp_server[64] = NTP_SERVER;

bool wifi_ntp_is_synced(void)
{
    return s_time_synced;
}

bool wifi_ntp_link_info(char ip[32], char ssid[33], int *rssi)
{
    if (ip) strcpy(ip, "0.0.0.0");
    if (ssid) ssid[0] = '\0';
    if (rssi) *rssi = 0;
    esp_netif_t *netif = esp_netif_get_handle_from_ifkey("WIFI_STA_DEF");
    esp_netif_ip_info_t ip_info;
    if (!netif || esp_netif_get_ip_info(netif, &ip_info) != ESP_OK || ip_info.ip.addr == 0)
        return false;
    if (ip) esp_ip4addr_ntoa(&ip_info.ip, ip, 32);
    wifi_ap_record_t ap;
    if (ssid && esp_wifi_sta_get_ap_info(&ap) == ESP_OK) {
        strncpy(ssid, (char *)ap.ssid, 32);
        ssid[32] = '\0';
        if (rssi) *rssi = ap.rssi;
    }
    return true;
}

const char *wifi_ntp_get_server(void)
{
    return s_ntp_server;
}

esp_err_t wifi_ntp_sync_now(const char *server)
{
    esp_sntp_config_t sntp = ESP_NETIF_SNTP_DEFAULT_CONFIG_MULTIPLE(3,
        ESP_SNTP_SERVER_LIST(NTP_SERVER, "time.google.com", "time.cloudflare.com"));
    sntp.start = true;
    sntp.wait_for_sync = true;
    esp_err_t se = esp_netif_sntp_init(&sntp);
    if (se != ESP_OK && se != ESP_ERR_INVALID_STATE) {
        ESP_LOGE(TAG, "esp_netif_sntp_init: %s", esp_err_to_name(se));
    }
    if (server && strlen(server) > 0) {
        strncpy(s_ntp_server, server, sizeof(s_ntp_server) - 1);
        s_ntp_server[sizeof(s_ntp_server) - 1] = '\0';
        esp_sntp_setservername(0, s_ntp_server);
    }
    s_time_synced = false;
    esp_sntp_restart();
    if (esp_netif_sntp_sync_wait(pdMS_TO_TICKS(5000)) == ESP_OK) {
        s_time_synced = true;
        return ESP_OK;
    }
    return ESP_FAIL;
}
