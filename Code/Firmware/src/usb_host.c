/*
 * usb_host.c - Native ESP32-S3 USB OTG Host (Port 2 J11) HID bridge.
 *
 * Uses ESP-IDF usb_host + usb_host_hid on GPIO 19 (D-) / GPIO 20 (D+) to
 * support USB HID boot keyboards, boot mice, and generic HID gamepads/joysticks.
 */

#include "usb_host.h"
#include "a2_disk.h"
#include "a2_web_input.h"
#include "boards_pins.h"
#include "q2e_protocol.h"

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#include "esp_err.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"
#include "usb/hid_host.h"
#include "usb/hid_usage_keyboard.h"
#include "usb/hid_usage_mouse.h"
#include "usb/usb_helpers.h"
#include "usb/usb_host.h"

static const char *TAG = "usb_host";

/* ---- Device tracking --------------------------------------------------- */

#define MAX_HID_DEVICES 8
#define REPEAT_INITIAL_US (500 * 1000)
#define REPEAT_PERIOD_US  (55 * 1000)

typedef enum {
    DEV_KIND_NONE = 0,
    DEV_KIND_KEYBOARD,
    DEV_KIND_MOUSE,
    DEV_KIND_GAMEPAD,
    DEV_KIND_OTHER,
} hid_dev_kind_t;

typedef struct {
    bool     present;
    bool     uses_report_id;
    uint8_t  report_id;
    uint16_t bit_off;
    uint8_t  bit_size;
    int32_t  log_min;
    int32_t  log_max;
} hid_field_t;

typedef struct {
    bool        valid;
    hid_field_t x;
    hid_field_t y;
    hid_field_t hat;
    hid_field_t btn[3];
    uint8_t     last_buttons;
    uint8_t     last_pdl0;
    uint8_t     last_pdl1;
} gamepad_map_t;

typedef struct {
    hid_host_device_handle_t handle;
    hid_dev_kind_t           kind;
    uint8_t                  prev_keys[6];
    uint8_t                  prev_mod;
    uint8_t                  kbd_btn;   /* PB0/PB1 from this keyboard's Alt/Win keys */
    gamepad_map_t            gp;
} hid_dev_slot_t;

typedef struct {
    hid_host_device_handle_t handle;
    hid_host_driver_event_t  event;
    void                    *arg;
    bool                     led_update; /* not a driver event: re-send the keyboard LEDs */
} host_evt_t;

static hid_dev_slot_t s_slots[MAX_HID_DEVICES];
static portMUX_TYPE   s_state_mux = portMUX_INITIALIZER_UNLOCKED; /* slots + shared pad state */
static QueueHandle_t  s_evt_queue = NULL;
static bool           s_initialized = false;

/* X-Input (Xbox 360 / 8BitDo default USB mode) state */
#define MAX_XINPUT_DEVS 2
typedef struct {
    bool                in_use;
    uint8_t             dev_addr;
    usb_device_handle_t dev_hdl;
    uint8_t             intf_num;
    uint8_t             ep;
    bool                inflight;   /* a transfer is submitted and its callback has not run */
    bool                gone;       /* the device was unplugged */
    usb_transfer_t     *xfer;
    uint8_t             last_buttons;
    uint8_t             last_pdl0;
    uint8_t             last_pdl1;
} xinput_dev_t;

static xinput_dev_t             s_xinput[MAX_XINPUT_DEVS];
static usb_host_client_handle_t s_xinput_client = NULL;

/* Shared keyboard / button state across connected devices */
static bool             s_caps_lock = false;
static uint8_t          s_kbd_buttons = 0;   /* PB0/PB1 from Alt/Win keys */
static uint8_t          s_gp_buttons = 0;    /* PB0/PB1/PB2 from gamepad */
static uint8_t          s_gp_pdl0 = Q2E_PKT_PADDLE_CENTER;
static uint8_t          s_gp_pdl1 = Q2E_PKT_PADDLE_CENTER;
static bool             s_reset_held = false;
static bool             s_repeat_active = false;
static uint8_t          s_repeat_ascii = 0;
static uint8_t          s_repeat_kc = 0;
static esp_timer_handle_t s_repeat_timer = NULL;
static uint32_t         s_kbd_reports = 0;
static uint32_t         s_kbd_nz = 0;
static uint8_t          s_kbd_last_kc = 0;

/* ---- Input forwarder ----------------------------------------------------
 * a2_send_*() takes the typing mutex with no timeout and then waits up to 100 ms on the input
 * queue, so calling it from a USB callback stalls the HID task (and, for X-Input, the client
 * task that also handles unplug) whenever a string is being typed.  The callbacks post here
 * without waiting; this task is the only one that calls a2_send_*(). */
typedef struct {
    uint8_t kind;
    uint8_t a, b, c;
} tx_msg_t;

enum { TX_KEY, TX_KEYS_UP, TX_RESET, TX_PAD, TX_MOUSE };

static QueueHandle_t s_tx_q = NULL;

static void tx_put(uint8_t kind, uint8_t a, uint8_t b, uint8_t c)
{
    const tx_msg_t m = { kind, a, b, c };
    if (s_tx_q && xQueueSend(s_tx_q, &m, 0) != pdTRUE) {
        ESP_LOGW(TAG, "input forwarder full, dropped kind %u", (unsigned)kind);
    }
}

static void tx_key(uint8_t ascii, uint8_t btns)        { tx_put(TX_KEY, ascii, btns, 0); }
static void tx_keys_up(void)                           { tx_put(TX_KEYS_UP, 0, 0, 0); }
static void tx_reset(bool down, uint8_t btns)          { tx_put(TX_RESET, down, btns, 0); }
static void tx_gamepad(uint8_t btns, uint8_t p0, uint8_t p1) { tx_put(TX_PAD, btns, p0, p1); }
static void tx_mouse(uint8_t btns, int8_t dx, int8_t dy)     { tx_put(TX_MOUSE, btns, (uint8_t)dx, (uint8_t)dy); }

static void tx_task(void *arg)
{
    (void)arg;
    tx_msg_t m;
    while (xQueueReceive(s_tx_q, &m, portMAX_DELAY) == pdTRUE) {
        switch (m.kind) {
        case TX_KEY:     a2_send_key_from(A2_INPUT_SRC_USB, m.a, m.b); break;
        case TX_KEYS_UP: a2_send_keys_up(); break;
        case TX_RESET:   a2_send_reset_from(A2_INPUT_SRC_USB, m.a != 0, m.b); break;
        case TX_PAD:     a2_send_gamepad_from(A2_INPUT_SRC_USB, m.a, m.b, m.c); break;
        case TX_MOUSE:   a2_send_mouse_from(A2_INPUT_SRC_USB, m.a, (int8_t)m.b, (int8_t)m.c); break;
        default: break;
        }
    }
}

/* ---- Slot helpers ------------------------------------------------------ */

static hid_dev_slot_t *slot_find(hid_host_device_handle_t handle)
{
    hid_dev_slot_t *found = NULL;
    taskENTER_CRITICAL(&s_state_mux);
    for (int i = 0; i < MAX_HID_DEVICES; i++) {
        if (s_slots[i].handle == handle) {
            found = &s_slots[i];
            break;
        }
    }
    taskEXIT_CRITICAL(&s_state_mux);
    return found;
}

static hid_dev_slot_t *slot_alloc(hid_host_device_handle_t handle)
{
    hid_dev_slot_t *res = NULL;
    taskENTER_CRITICAL(&s_state_mux);
    for (int i = 0; i < MAX_HID_DEVICES; i++) {
        if (s_slots[i].handle == handle) {
            res = &s_slots[i];
            break;
        }
    }
    if (!res) {
        for (int i = 0; i < MAX_HID_DEVICES; i++) {
            if (!s_slots[i].handle) {
                memset(&s_slots[i], 0, sizeof(s_slots[i]));
                s_slots[i].handle = handle;
                res = &s_slots[i];
                break;
            }
        }
    }
    taskEXIT_CRITICAL(&s_state_mux);
    return res;
}

static void slot_free(hid_host_device_handle_t handle)
{
    taskENTER_CRITICAL(&s_state_mux);
    for (int i = 0; i < MAX_HID_DEVICES; i++) {
        if (s_slots[i].handle == handle) {
            memset(&s_slots[i], 0, sizeof(s_slots[i]));
            break;
        }
    }
    taskEXIT_CRITICAL(&s_state_mux);
}

/* PB0/PB1 held on any keyboard, so a second keyboard cannot clear the first's.
 * Caller must hold s_state_mux. */
static uint8_t kbd_buttons_all_locked(void)
{
    uint8_t b = 0;
    for (int i = 0; i < MAX_HID_DEVICES; i++) {
        if (s_slots[i].handle && s_slots[i].kind == DEV_KIND_KEYBOARD) b |= s_slots[i].kbd_btn;
    }
    return b;
}

static uint8_t current_buttons(void)
{
    taskENTER_CRITICAL(&s_state_mux);
    const uint8_t b = (s_kbd_buttons | s_gp_buttons) & Q2E_PKT_BTN_MASK;
    taskEXIT_CRITICAL(&s_state_mux);
    return b;
}

static void notify_splash_usb(void)
{
    q2e_usb_host_status_t hs = {0};
    q2e_usb_host_get_status(&hs);
    a2_disk_splash_usb(hs.gamepads > 0, hs.keyboards > 0, hs.mice > 0, usb_host_fault_get());
}

/* ---- Key repeat timer -------------------------------------------------- */

static bool repeat_is_active(uint8_t *kc_out)
{
    taskENTER_CRITICAL(&s_state_mux);
    const bool active = s_repeat_active;
    if (kc_out) *kc_out = s_repeat_kc;
    taskEXIT_CRITICAL(&s_state_mux);
    return active;
}

static void repeat_stop(void)
{
    taskENTER_CRITICAL(&s_state_mux);
    s_repeat_active = false;
    s_repeat_ascii = 0;
    s_repeat_kc = 0;
    taskEXIT_CRITICAL(&s_state_mux);
    if (s_repeat_timer) {
        esp_timer_stop(s_repeat_timer);
    }
}

static void repeat_start(uint8_t ascii, uint8_t kc)
{
    taskENTER_CRITICAL(&s_state_mux);
    s_repeat_active = true;
    s_repeat_ascii = ascii;
    s_repeat_kc = kc;
    taskEXIT_CRITICAL(&s_state_mux);
    if (s_repeat_timer) {
        esp_timer_stop(s_repeat_timer);
        esp_timer_start_once(s_repeat_timer, REPEAT_INITIAL_US);
    }
}

static void repeat_timer_cb(void *arg)
{
    (void)arg;
    taskENTER_CRITICAL(&s_state_mux);
    const bool active = s_repeat_active;
    const uint8_t ascii = s_repeat_ascii;
    const uint8_t btns = (s_kbd_buttons | s_gp_buttons) & Q2E_PKT_BTN_MASK;
    taskEXIT_CRITICAL(&s_state_mux);
    if (active) {
        tx_key(ascii, btns);
        if (s_repeat_timer) {
            esp_timer_start_once(s_repeat_timer, REPEAT_PERIOD_US);
        }
    }
}

/* ---- HID Keyboard translation ------------------------------------------ */

static const uint8_t s_digit_unshifted[10] = { '1', '2', '3', '4', '5', '6', '7', '8', '9', '0' };
static const uint8_t s_digit_shifted[10]   = { '!', '@', '#', '$', '%', '^', '&', '*', '(', ')' };

/* HID usages 0x2D..0x38: - = [ ] \ # ; ' ` , . / */
static const uint8_t s_punct_unshifted[12] = { '-', '=', '[', ']', '\\', '\\', ';', '\'', '`', ',', '.', '/' };
static const uint8_t s_punct_shifted[12]   = { '_', '+', '{', '}', '|',  '|',  ':', '"',  '~', '<', '>', '?' };

static bool is_reset_keycode(uint8_t kc, bool ctrl)
{
    if (!ctrl) return false;
    return kc == HID_KEY_END || kc == HID_KEY_PAUSE || kc == HID_KEY_F12;
}

static int hid_key_to_ascii(uint8_t kc, bool shift, bool ctrl)
{
    if (kc >= HID_KEY_A && kc <= HID_KEY_Z) {
        const uint8_t idx = kc - HID_KEY_A;
        if (ctrl) return (uint8_t)(idx + 1);
        return (uint8_t)((shift ^ s_caps_lock) ? ('A' + idx) : ('a' + idx));
    }
    if (kc >= HID_KEY_1 && kc <= HID_KEY_0) {
        const uint8_t idx = kc - HID_KEY_1;
        if (ctrl && kc == HID_KEY_2) return 0x00; /* Ctrl-@ */
        if (ctrl && kc == HID_KEY_6) return 0x1E; /* Ctrl-^ */
        return shift ? s_digit_shifted[idx] : s_digit_unshifted[idx];
    }
    if (kc >= HID_KEY_MINUS && kc <= HID_KEY_SLASH) {
        const uint8_t idx = kc - HID_KEY_MINUS;
        if (ctrl) {
            if (kc == HID_KEY_MINUS) return 0x1F;         /* Ctrl-_ */
            if (kc == HID_KEY_OPEN_BRACKET) return 0x1B;  /* Ctrl-[ */
            if (kc == HID_KEY_BACK_SLASH || kc == HID_KEY_SHARP) return 0x1C;
            if (kc == HID_KEY_CLOSE_BRACKET) return 0x1D; /* Ctrl-] */
        }
        return shift ? s_punct_shifted[idx] : s_punct_unshifted[idx];
    }

    switch (kc) {
    case HID_KEY_ENTER:
    case HID_KEY_KEYPAD_ENTER: return '\r';
    case HID_KEY_ESC:          return 0x1B;
    case HID_KEY_DEL:          return 0x7F; /* Backspace -> Apple //e DELETE */
    case HID_KEY_DELETE:       return 0x7F;
    case HID_KEY_TAB:          return '\t';
    case HID_KEY_SPACE:        return ' ';
    case HID_KEY_LEFT:         return 0x08;
    case HID_KEY_RIGHT:        return 0x15;
    case HID_KEY_DOWN:         return 0x0A;
    case HID_KEY_UP:           return 0x0B;
    /* Keypad (treated as numeric + operators) */
    case HID_KEY_KEYPAD_DIV:      return '/';
    case HID_KEY_KEYPAD_MUL:      return '*';
    case HID_KEY_KEYPAD_SUB:      return '-';
    case HID_KEY_KEYPAD_ADD:      return '+';
    case HID_KEY_KEYPAD_1:        return '1';
    case HID_KEY_KEYPAD_2:        return '2';
    case HID_KEY_KEYPAD_3:        return '3';
    case HID_KEY_KEYPAD_4:        return '4';
    case HID_KEY_KEYPAD_5:        return '5';
    case HID_KEY_KEYPAD_6:        return '6';
    case HID_KEY_KEYPAD_7:        return '7';
    case HID_KEY_KEYPAD_8:        return '8';
    case HID_KEY_KEYPAD_9:        return '9';
    case HID_KEY_KEYPAD_0:        return '0';
    case HID_KEY_KEYPAD_DELETE:   return '.';
    default:                      return -1;
    }
}

/* The keypad always types digits, so NumLock stays lit; Caps Lock follows the emulated state. */
static uint8_t kbd_leds(void)
{
    return (uint8_t)(0x01 | (s_caps_lock ? 0x02 : 0x00));
}

/* A class request cannot be sent from the report callback, so hand it to hid_evt_task. */
static void kbd_led_request(void)
{
    const host_evt_t evt = { .led_update = true };
    if (s_evt_queue) xQueueSend(s_evt_queue, &evt, 0);
}

static bool key_in_array(uint8_t kc, const uint8_t arr[6])
{
    for (int i = 0; i < 6; i++) {
        if (arr[i] == kc) return true;
    }
    return false;
}

static void handle_keyboard_report(hid_dev_slot_t *slot, const uint8_t *data, size_t len)
{
    s_kbd_reports++;
    if (len > 0) {
        for (size_t i = 0; i < len && i < 16; i++) {
            if (data[i] != 0) { s_kbd_nz++; break; }
        }
    }
    if (len == 9) {
        /* Some keyboards include a 1-byte Report ID prefix */
        data++;
        len--;
    }
    if (len < 8) return;

    const hid_keyboard_input_report_boot_t *rep = (const hid_keyboard_input_report_boot_t *)data;
    /* Ignore 6KRO rollover/phantom reports (0x01 in key slots) so we do not
     * send spurious keys-up or overwrite prev_keys. */
    for (int i = 0; i < 6; i++) {
        if (rep->key[i] == HID_KEY_ROLLOVER) {
            return;
        }
    }
    const uint8_t mod = rep->modifier.val;
    const bool ctrl  = (mod & (HID_LEFT_CONTROL | HID_RIGHT_CONTROL)) != 0;
    const bool shift = (mod & (HID_LEFT_SHIFT | HID_RIGHT_SHIFT)) != 0;

    uint8_t new_kbd_btn = 0;
    if (mod & (HID_LEFT_ALT | HID_LEFT_GUI))   new_kbd_btn |= Q2E_PKT_BTN_PB0; /* PB0: Open Apple */
    if (mod & (HID_RIGHT_ALT | HID_RIGHT_GUI)) new_kbd_btn |= Q2E_PKT_BTN_PB1; /* PB1: Closed Apple */

    taskENTER_CRITICAL(&s_state_mux);
    slot->kbd_btn = new_kbd_btn;
    const uint8_t all_btn = kbd_buttons_all_locked();
    const bool btn_changed = (all_btn != s_kbd_buttons);
    s_kbd_buttons = all_btn;
    const uint8_t btns = (s_kbd_buttons | s_gp_buttons) & Q2E_PKT_BTN_MASK;
    taskEXIT_CRITICAL(&s_state_mux);

    /* Detect newly pressed keys and check whether any printable/reset key is held */
    bool any_nonmod_down = false;
    bool reset_now = false;
    bool sent_key = false;

    for (int i = 0; i < 6; i++) {
        const uint8_t kc = rep->key[i];
        if (kc == 0 || kc == HID_KEY_ROLLOVER || kc == HID_KEY_POST_FAIL ||
            kc == HID_KEY_ERROR_UNDEFINED) {
            continue;
        }
        if (is_reset_keycode(kc, ctrl)) {
            reset_now = true;
            continue;
        }
        if (kc == HID_KEY_CAPS_LOCK) {
            if (!key_in_array(kc, slot->prev_keys)) {
                s_caps_lock = !s_caps_lock;
                kbd_led_request();
            }
            continue;
        }
        any_nonmod_down = true;
        if (!key_in_array(kc, slot->prev_keys)) {
            const int ascii = hid_key_to_ascii(kc, shift, ctrl);
            s_kbd_last_kc = kc;
            if (ascii >= 0) {
                tx_key((uint8_t)ascii, btns);
                repeat_start((uint8_t)ascii, kc);
                sent_key = true;
            }
        }
    }

    if (reset_now != s_reset_held) {
        s_reset_held = reset_now;
        tx_reset(reset_now, btns);
        if (reset_now) repeat_stop();
    } else if (btn_changed && !sent_key) {
        /* Latch PB0/PB1 immediately without disturbing paddle values */
        tx_reset(s_reset_held, btns);
    }

    /* Check if all non-modifier keys were released */
    const bool prev_ctrl = (slot->prev_mod & (HID_LEFT_CONTROL | HID_RIGHT_CONTROL)) != 0;
    bool prev_any_down = false;
    for (int i = 0; i < 6; i++) {
        const uint8_t kc = slot->prev_keys[i];
        if (kc != 0 && kc != HID_KEY_CAPS_LOCK && !is_reset_keycode(kc, prev_ctrl)) {
            prev_any_down = true;
            break;
        }
    }

    if (!any_nonmod_down) {
        repeat_stop();
        if (prev_any_down) {
            tx_keys_up();
        }
    } else {
        uint8_t rep_kc = 0;
        if (repeat_is_active(&rep_kc)) {
            /* Stop repeating if the key that started repeat was released */
            bool repeat_still_held = false;
            for (int i = 0; i < 6; i++) {
                if (rep->key[i] == rep_kc) {
                    repeat_still_held = true;
                    break;
                }
            }
            if (!repeat_still_held) repeat_stop();
        }
    }

    memcpy(slot->prev_keys, rep->key, 6);
    slot->prev_mod = mod;
}

/* ---- HID Mouse translation --------------------------------------------- */

/* Mice report at 125-1000 Hz and tx_mouse() can block up to 100 ms on a full 32-deep input
 * queue (stalling the HID task), so deltas are summed and sent at most every MOUSE_FLUSH_US.  A
 * button change flushes at once. */
#define MOUSE_FLUSH_US (8 * 1000)

static portMUX_TYPE       s_mouse_mux = portMUX_INITIALIZER_UNLOCKED;
static int32_t            s_mouse_dx, s_mouse_dy;
static uint8_t            s_mouse_btn, s_mouse_btn_sent;
static esp_timer_handle_t s_mouse_timer = NULL;

static int8_t clamp_i8(int32_t v)
{
    return (int8_t)(v > Q2E_PKT_MOUSE_DELTA_MAX ? Q2E_PKT_MOUSE_DELTA_MAX :
                    (v < -Q2E_PKT_MOUSE_DELTA_MAX ? -Q2E_PKT_MOUSE_DELTA_MAX : v));
}

static void mouse_flush(void)
{
    taskENTER_CRITICAL(&s_mouse_mux);
    const int8_t  dx   = clamp_i8(s_mouse_dx);
    const int8_t  dy   = clamp_i8(s_mouse_dy);
    const uint8_t btn  = s_mouse_btn;
    const bool    send = dx || dy || btn != s_mouse_btn_sent;
    s_mouse_dx -= dx;
    s_mouse_dy -= dy;
    s_mouse_btn_sent = btn;
    const bool more = s_mouse_dx || s_mouse_dy;
    taskEXIT_CRITICAL(&s_mouse_mux);
    if (send) tx_mouse(btn, dx, dy);
    if (more && s_mouse_timer) esp_timer_start_once(s_mouse_timer, MOUSE_FLUSH_US);
}

static void mouse_timer_cb(void *arg)
{
    (void)arg;
    mouse_flush();
}

static void mouse_reset(void)
{
    taskENTER_CRITICAL(&s_mouse_mux);
    s_mouse_dx = s_mouse_dy = 0;
    s_mouse_btn = 0;
    taskEXIT_CRITICAL(&s_mouse_mux);
    mouse_flush(); /* releases a button that was down when the mouse was unplugged */
}

static void handle_mouse_report(const uint8_t *data, size_t len)
{
    if (len < 3) return;
    taskENTER_CRITICAL(&s_mouse_mux);
    s_mouse_btn = data[0] & Q2E_PKT_MOUSE_BTN_MASK;
    s_mouse_dx += (int8_t)data[1];
    s_mouse_dy += (int8_t)data[2];
    const bool btn_changed = s_mouse_btn != s_mouse_btn_sent;
    taskEXIT_CRITICAL(&s_mouse_mux);

    if (btn_changed) {
        if (s_mouse_timer) esp_timer_stop(s_mouse_timer);
        mouse_flush();
    } else if (s_mouse_timer && !esp_timer_is_active(s_mouse_timer)) {
        esp_timer_start_once(s_mouse_timer, MOUSE_FLUSH_US);
    }
}

/* ---- Generic HID Report Descriptor parser (Gamepads / Joysticks) ------- */

static uint32_t read_u32_le(const uint8_t *p, uint8_t sz)
{
    uint32_t v = 0;
    for (uint8_t i = 0; i < sz; i++) {
        v |= ((uint32_t)p[i]) << (8 * i);
    }
    return v;
}

static int32_t read_s32_le(const uint8_t *p, uint8_t sz)
{
    uint32_t v = read_u32_le(p, sz);
    if (sz == 1 && (v & 0x80))   return (int32_t)(v | 0xFFFFFF00U);
    if (sz == 2 && (v & 0x8000)) return (int32_t)(v | 0xFFFF0000U);
    return (int32_t)v;
}

#define MAX_LOCAL_USAGES 32
#define MAX_REPORT_IDS   16

typedef struct {
    uint8_t  id;
    uint16_t bit_off;
} report_off_t;

static uint16_t *find_report_off(report_off_t *tbl, int *cnt, uint8_t id)
{
    for (int i = 0; i < *cnt; i++) {
        if (tbl[i].id == id) return &tbl[i].bit_off;
    }
    if (*cnt < MAX_REPORT_IDS) {
        tbl[*cnt].id = id;
        tbl[*cnt].bit_off = 0;
        return &tbl[(*cnt)++].bit_off;
    }
    return &tbl[0].bit_off;
}

static bool parse_gamepad_descriptor(const uint8_t *desc, size_t len, gamepad_map_t *map)
{
    memset(map, 0, sizeof(*map));
    map->last_pdl0 = Q2E_PKT_PADDLE_CENTER;
    map->last_pdl1 = Q2E_PKT_PADDLE_CENTER;

    uint16_t usage_page = 0;
    int32_t  log_min = 0;
    int32_t  log_max = 0;
    uint16_t report_size = 0;
    uint16_t report_count = 0;
    uint8_t  report_id = 0;
    bool     uses_report_id = false;

    uint32_t local_usages[MAX_LOCAL_USAGES];
    int      local_usage_cnt = 0;
    uint32_t usage_min = 0;
    uint32_t usage_max = 0;
    bool     has_usage_range = false;
    bool     is_gamepad_app = false;
    bool     not_a_pad = false; /* a mouse, keyboard or keypad collection is also present */

    struct { uint16_t up; int32_t lmin, lmax; uint16_t rs, rc; uint8_t rid; bool uses; } stk[4];
    int sp = 0;

    report_off_t off_tbl[MAX_REPORT_IDS];
    int off_cnt = 1;
    off_tbl[0].id = 0;
    off_tbl[0].bit_off = 0;

    size_t pos = 0;
    while (pos < len) {
        const uint8_t prefix = desc[pos++];
        if (prefix == 0xFE) {
            /* Long item: size byte + tag byte + payload */
            if (pos + 2 > len) break;
            const uint8_t lsz = desc[pos];
            pos += 2 + lsz;
            continue;
        }
        uint8_t bsize = prefix & 0x03;
        if (bsize == 3) bsize = 4;
        const uint8_t btype = (prefix >> 2) & 0x03;
        const uint8_t btag  = (prefix >> 4) & 0x0F;
        if (pos + bsize > len) break;

        const uint8_t *d = &desc[pos];
        pos += bsize;

        if (btype == 1) { /* Global */
            switch (btag) {
            case 0x0: usage_page   = (uint16_t)read_u32_le(d, bsize); break;
            case 0x1: log_min      = read_s32_le(d, bsize); break;
            case 0x2: log_max      = read_s32_le(d, bsize); break;
            case 0x7: report_size  = (uint16_t)read_u32_le(d, bsize); break;
            case 0x8: report_id    = (uint8_t)read_u32_le(d, bsize);
                      uses_report_id = true;
                      break;
            case 0x9: report_count = (uint16_t)read_u32_le(d, bsize); break;
            case 0xA: /* Push */
                if (sp < 4) {
                    stk[sp].up = usage_page;  stk[sp].lmin = log_min;  stk[sp].lmax = log_max;
                    stk[sp].rs = report_size; stk[sp].rc = report_count;
                    stk[sp].rid = report_id;  stk[sp].uses = uses_report_id;
                    sp++;
                }
                break;
            case 0xB: /* Pop */
                if (sp > 0) {
                    sp--;
                    usage_page = stk[sp].up;  log_min = stk[sp].lmin;  log_max = stk[sp].lmax;
                    report_size = stk[sp].rs; report_count = stk[sp].rc;
                    report_id = stk[sp].rid;  uses_report_id = stk[sp].uses;
                }
                break;
            default: break;
            }
        } else if (btype == 2) { /* Local */
            const uint32_t u = read_u32_le(d, bsize);
            switch (btag) {
            case 0x0:
                if (local_usage_cnt < MAX_LOCAL_USAGES) {
                    local_usages[local_usage_cnt++] = u;
                }
                break;
            case 0x1: usage_min = u; has_usage_range = true; break;
            case 0x2: usage_max = u; has_usage_range = true; break;
            default: break;
            }
        } else if (btype == 0) { /* Main */
            if (btag == 0xA) { /* Collection */
                const uint32_t col_type = read_u32_le(d, bsize);
                if (col_type == 0x01 && usage_page == 0x01 && local_usage_cnt > 0) {
                    const uint32_t app_u = local_usages[0] & 0xFFFF;
                    if (app_u == 0x04 || app_u == 0x05 || app_u == 0x08) {
                        is_gamepad_app = true;
                    } else if (app_u == 0x02 || app_u == 0x06 || app_u == 0x07) {
                        not_a_pad = true;
                    }
                }
            } else if (btag == 0x8) { /* Input */
                const uint32_t flags = read_u32_le(d, bsize);
                uint16_t *cur_off = find_report_off(off_tbl, &off_cnt, report_id);
                const bool is_const = (flags & 0x01) != 0;

                if (!is_const && report_size > 0 && report_count > 0) {
                    for (uint16_t i = 0; i < report_count; i++) {
                        uint32_t u = 0;
                        if (has_usage_range) {
                            u = usage_min + i;
                            if (u > usage_max) u = usage_max;
                        } else if (local_usage_cnt > 0) {
                            u = (i < local_usage_cnt) ? local_usages[i] : local_usages[local_usage_cnt - 1];
                        }
                        const uint16_t up = (u >> 16) ? (uint16_t)(u >> 16) : usage_page;
                        const uint16_t uid = (uint16_t)(u & 0xFFFF);

                        hid_field_t *dst = NULL;
                        if (up == 0x01) { /* Generic Desktop */
                            if (uid == 0x30 && !map->x.present)        dst = &map->x;
                            else if (uid == 0x31 && !map->y.present)   dst = &map->y;
                            else if (uid == 0x39 && !map->hat.present) dst = &map->hat;
                        } else if (up == 0x09 && uid >= 1 && uid <= 3) { /* Buttons 1..3 */
                            if (!map->btn[uid - 1].present) dst = &map->btn[uid - 1];
                        }

                        if (dst) {
                            dst->present        = true;
                            dst->uses_report_id = uses_report_id;
                            dst->report_id      = report_id;
                            dst->bit_off        = *cur_off + i * report_size;
                            dst->bit_size       = (uint8_t)report_size;
                            dst->log_min        = log_min;
                            dst->log_max        = log_max;
                        }
                    }
                }
                *cur_off += report_size * report_count;
            }
            /* Main item clears local state */
            local_usage_cnt = 0;
            has_usage_range = false;
        }
    }

    /* A pad declares a joystick/gamepad collection; without one, X + Y + button 1 is the fallback.
     * Any one of those alone is not enough: a mouse in report protocol has them too and would
     * otherwise drive the paddles. */
    map->valid = !not_a_pad &&
                 (is_gamepad_app || (map->x.present && map->y.present && map->btn[0].present));
    return map->valid;
}

static bool extract_field(const hid_field_t *f, const uint8_t *data, size_t len, int32_t *out)
{
    if (!f->present || f->bit_size == 0 || f->bit_size > 32) return false;
    const uint8_t *payload = data;
    size_t plen = len;
    if (f->uses_report_id) {
        if (plen < 1 || data[0] != f->report_id) return false;
        payload++;
        plen--;
    }
    if ((size_t)(f->bit_off + f->bit_size) > plen * 8) return false;

    uint32_t raw = 0;
    for (uint8_t b = 0; b < f->bit_size; b++) {
        const uint16_t bit_idx = f->bit_off + b;
        if (payload[bit_idx >> 3] & (1U << (bit_idx & 7))) {
            raw |= (1UL << b);
        }
    }
    if (f->log_min < 0 && f->bit_size < 32) {
        const uint32_t sign_bit = 1UL << (f->bit_size - 1);
        if (raw & sign_bit) raw |= ~((1UL << f->bit_size) - 1);
    }
    *out = (int32_t)raw;
    return true;
}

static uint8_t scale_axis_to_paddle(int32_t val, int32_t lmin, int32_t lmax)
{
    if (lmax <= lmin) return Q2E_PKT_PADDLE_CENTER;
    if (val < lmin) val = lmin;
    if (val > lmax) val = lmax;
    const int64_t span = (int64_t)lmax - (int64_t)lmin;
    const int64_t num  = ((int64_t)val - (int64_t)lmin) * 255;
    int32_t pdl = (int32_t)((num + span / 2) / span);
    if (pdl >= Q2E_PKT_PADDLE_CENTER - 10 && pdl <= Q2E_PKT_PADDLE_CENTER + 10) pdl = Q2E_PKT_PADDLE_CENTER; /* ~8% center deadzone */
    if (pdl < 0) pdl = 0;
    if (pdl > 255) pdl = 255;
    return (uint8_t)pdl;
}

/* ---- Gamepad state shared by HID and X-Input pads ---------------------- */

/* True when a new paddle value is not worth a packet: an analog stick idles a few counts noisy, so
 * drift under 3 is dropped unless the value lands on an end or the centre. */
static bool pad_near(uint8_t now, uint8_t last)
{
    if (now == last) return true;
    if (now == 0 || now == 255 || now == Q2E_PKT_PADDLE_CENTER) return false;
    const int d = (int)now - (int)last;
    return d < 3 && d > -3;
}

static void gp_publish(uint8_t *last_btn, uint8_t *last_p0, uint8_t *last_p1,
                       uint8_t btns, uint8_t p0, uint8_t p1)
{
    if (btns == *last_btn && pad_near(p0, *last_p0) && pad_near(p1, *last_p1)) return;
    *last_btn = btns;
    *last_p0  = p0;
    *last_p1  = p1;
    taskENTER_CRITICAL(&s_state_mux);
    s_gp_buttons = btns;
    s_gp_pdl0    = p0;
    s_gp_pdl1    = p1;
    taskEXIT_CRITICAL(&s_state_mux);
    tx_gamepad(current_buttons(), p0, p1);
}

static int pads_connected_locked(void)
{
    int n = 0;
    for (int i = 0; i < MAX_HID_DEVICES; i++) {
        if (s_slots[i].handle && s_slots[i].kind == DEV_KIND_GAMEPAD) n++;
    }
    for (int i = 0; i < MAX_XINPUT_DEVS; i++) {
        if (s_xinput[i].in_use) n++;
    }
    return n;
}

static int pads_connected(void)
{
    taskENTER_CRITICAL(&s_state_mux);
    const int n = pads_connected_locked();
    taskEXIT_CRITICAL(&s_state_mux);
    return n;
}

/* Called after a pad is gone: centre the paddles only when no other pad is still plugged in. */
static void gp_release_if_none(void)
{
    if (pads_connected() > 0) return;
    taskENTER_CRITICAL(&s_state_mux);
    s_gp_buttons = 0;
    s_gp_pdl0 = Q2E_PKT_PADDLE_CENTER;
    s_gp_pdl1 = Q2E_PKT_PADDLE_CENTER;
    taskEXIT_CRITICAL(&s_state_mux);
    tx_gamepad(current_buttons(), Q2E_PKT_PADDLE_CENTER, Q2E_PKT_PADDLE_CENTER);
}

static void handle_generic_report(hid_dev_slot_t *slot, const uint8_t *data, size_t len)
{
    gamepad_map_t *gp = &slot->gp;
    if (!gp->valid) return;

    uint8_t pdl0 = gp->last_pdl0;
    uint8_t pdl1 = gp->last_pdl1;
    int32_t v = 0;

    if (extract_field(&gp->x, data, len, &v)) {
        pdl0 = scale_axis_to_paddle(v, gp->x.log_min, gp->x.log_max);
    }
    if (extract_field(&gp->y, data, len, &v)) {
        pdl1 = scale_axis_to_paddle(v, gp->y.log_min, gp->y.log_max);
    }

    if (extract_field(&gp->hat, data, len, &v) && v >= gp->hat.log_min && v <= gp->hat.log_max) {
        const int32_t dir = v - gp->hat.log_min;
        if (dir == 0 || dir == 1 || dir == 7) pdl1 = 0;   /* N */
        if (dir == 3 || dir == 4 || dir == 5) pdl1 = 255; /* S */
        if (dir == 5 || dir == 6 || dir == 7) pdl0 = 0;   /* W */
        if (dir == 1 || dir == 2 || dir == 3) pdl0 = 255; /* E */
    }

    uint8_t btns = 0;
    for (int i = 0; i < 3; i++) {
        if (extract_field(&gp->btn[i], data, len, &v) && v != 0) {
            btns |= (uint8_t)(1U << i);
        }
    }

    gp_publish(&gp->last_buttons, &gp->last_pdl0, &gp->last_pdl1, btns, pdl0, pdl1);
}

/* ---- USB HID Host callbacks & event loop ------------------------------- */

static void hid_interface_cb(hid_host_device_handle_t handle,
                             const hid_host_interface_event_t event,
                             void *arg)
{
    (void)arg;
    hid_host_dev_params_t params;
    if (hid_host_device_get_params(handle, &params) != ESP_OK) return;

    switch (event) {
    case HID_HOST_INTERFACE_EVENT_INPUT_REPORT: {
        uint8_t data[128];
        size_t len = 0;
        if (hid_host_device_get_raw_input_report_data(handle, data, sizeof(data), &len) != ESP_OK) {
            break;
        }
        hid_dev_slot_t *slot = slot_find(handle);
        if (!slot) break;
        if (slot->kind == DEV_KIND_KEYBOARD) {
            handle_keyboard_report(slot, data, len);
        } else if (slot->kind == DEV_KIND_MOUSE) {
            handle_mouse_report(data, len);
        } else if (slot->kind == DEV_KIND_GAMEPAD) {
            handle_generic_report(slot, data, len);
        }
        break;
    }
    case HID_HOST_INTERFACE_EVENT_DISCONNECTED: {
        hid_dev_slot_t *slot = slot_find(handle);
        const hid_dev_kind_t kind = slot ? slot->kind : DEV_KIND_NONE;
        ESP_LOGI(TAG, "HID device disconnected (kind=%d)", (int)kind);
        if (kind == DEV_KIND_KEYBOARD) {
            repeat_stop();
            taskENTER_CRITICAL(&s_state_mux);
            if (slot) slot->kbd_btn = 0;
            s_kbd_buttons = kbd_buttons_all_locked();
            taskEXIT_CRITICAL(&s_state_mux);
            s_reset_held  = false;
            tx_keys_up();
            tx_reset(false, current_buttons());
        } else if (kind == DEV_KIND_MOUSE) {
            mouse_reset();
        }
        slot_free(handle);
        if (kind == DEV_KIND_GAMEPAD) gp_release_if_none();
        hid_host_device_close(handle);
        notify_splash_usb();
        break;
    }
    case HID_HOST_INTERFACE_EVENT_TRANSFER_ERROR:
        ESP_LOGW(TAG, "HID transfer error (proto=%d)", (int)params.proto);
        break;
    default:
        break;
    }
}

/* One keyboard, one mouse, one pad: the //e has a single keyboard, one paddle pair and one mouse,
 * so a second device of a kind is left unclaimed.  X-Input pads count as pads. */
static void handle_device_connected(hid_host_device_handle_t handle)
{
    hid_host_dev_params_t params;
    if (hid_host_device_get_params(handle, &params) != ESP_OK) return;

    hid_dev_slot_t *slot = slot_alloc(handle);
    if (!slot) {
        ESP_LOGW(TAG, "No free HID device slots (max %d)", MAX_HID_DEVICES);
        return;
    }

    const hid_host_device_config_t dev_cfg = {
        .callback     = hid_interface_cb,
        .callback_arg = NULL,
    };
    if (hid_host_device_open(handle, &dev_cfg) != ESP_OK) {
        ESP_LOGW(TAG, "hid_host_device_open failed");
        slot_free(handle);
        return;
    }

    hid_dev_kind_t kind = DEV_KIND_OTHER;
    if (params.sub_class == HID_SUBCLASS_BOOT_INTERFACE && params.proto == HID_PROTOCOL_KEYBOARD) {
        kind = DEV_KIND_KEYBOARD;
        esp_err_t sp_err = hid_class_request_set_protocol(handle, HID_REPORT_PROTOCOL_BOOT);
        esp_err_t si_err = hid_class_request_set_idle(handle, 0, 0);
        ESP_LOGI(TAG, "USB HID Keyboard connected (addr=%u, set_protocol=%s, set_idle=%s)",
                 params.addr, esp_err_to_name(sp_err), esp_err_to_name(si_err));
    } else if (params.sub_class == HID_SUBCLASS_BOOT_INTERFACE && params.proto == HID_PROTOCOL_MOUSE) {
        kind = DEV_KIND_MOUSE;
        /* handle_mouse_report() reads the 3-byte boot layout; a mouse left in report protocol may
         * prefix a report ID or use 12/16-bit axes. */
        esp_err_t sp_err = hid_class_request_set_protocol(handle, HID_REPORT_PROTOCOL_BOOT);
        ESP_LOGI(TAG, "USB HID Mouse connected (addr=%u, set_protocol=%s)",
                 params.addr, esp_err_to_name(sp_err));
    } else {
        size_t desc_len = 0;
        const uint8_t *desc = hid_host_get_report_descriptor(handle, &desc_len);
        if (desc && desc_len > 0 && parse_gamepad_descriptor(desc, desc_len, &slot->gp)) {
            kind = DEV_KIND_GAMEPAD;
            ESP_LOGI(TAG, "USB HID Gamepad connected (addr=%u, x=%d y=%d hat=%d btn0=%d)",
                     params.addr, slot->gp.x.present, slot->gp.y.present,
                     slot->gp.hat.present, slot->gp.btn[0].present);
        } else {
            kind = DEV_KIND_OTHER;
            ESP_LOGI(TAG, "USB HID other intf started for log (addr=%u, proto=%d, desc=%u bytes)",
                     params.addr, (int)params.proto, (unsigned)desc_len);
        }
    }

    bool dup = false;
    taskENTER_CRITICAL(&s_state_mux);
    slot->kind = kind;
    if (kind != DEV_KIND_OTHER) {
        for (int i = 0; i < MAX_HID_DEVICES; i++) {
            if (s_slots[i].handle && &s_slots[i] != slot && s_slots[i].kind == kind) {
                dup = true;
                break;
            }
        }
        if (!dup && kind == DEV_KIND_GAMEPAD && pads_connected_locked() > 1) {
            dup = true;
        }
    }
    taskEXIT_CRITICAL(&s_state_mux);

    if (dup) {
        ESP_LOGW(TAG, "Second HID device of kind %d ignored (one keyboard, mouse and pad only)",
                 (int)kind);
        slot_free(handle);
        hid_host_device_close(handle);
        return;
    }

    esp_err_t start_err = hid_host_device_start(handle);
    ESP_LOGI(TAG, "hid_host_device_start(kind=%d): %s", (int)slot->kind, esp_err_to_name(start_err));
    if (start_err != ESP_OK) {
        slot_free(handle);
        hid_host_device_close(handle);
    } else {
        if (slot->kind == DEV_KIND_KEYBOARD) {
            uint8_t leds = kbd_leds();
            esp_err_t sr_err = hid_class_request_set_report(handle, HID_REPORT_TYPE_OUTPUT, 0, &leds, 1);
            ESP_LOGI(TAG, "KBD set_report(LEDs=0x%02X): %s", leds, esp_err_to_name(sr_err));
        }
        notify_splash_usb();
    }
}

static void hid_driver_cb(hid_host_device_handle_t handle,
                          const hid_host_driver_event_t event,
                          void *arg)
{
    const host_evt_t evt = {
        .handle = handle,
        .event  = event,
        .arg    = arg,
    };
    if (s_evt_queue) {
        xQueueSend(s_evt_queue, &evt, 0);
    }
}

static void usb_lib_task(void *arg)
{
    const usb_host_config_t host_cfg = {
        .skip_phy_setup = false,
        .intr_flags     = ESP_INTR_FLAG_LOWMED,
    };
    esp_err_t err = usb_host_install(&host_cfg);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "usb_host_install failed: %s", esp_err_to_name(err));
        xTaskNotify((TaskHandle_t)arg, (uint32_t)err, eSetValueWithOverwrite);
        vTaskDelete(NULL);
        return;
    }
    xTaskNotify((TaskHandle_t)arg, ESP_OK, eSetValueWithOverwrite);

    while (true) {
        uint32_t flags = 0;
        usb_host_lib_handle_events(portMAX_DELAY, &flags);
        if (flags & USB_HOST_LIB_EVENT_FLAGS_NO_CLIENTS) {
            usb_host_device_free_all();
        }
    }
}

static void kbd_leds_apply(void)
{
    uint8_t leds = kbd_leds();
    hid_host_device_handle_t targets[MAX_HID_DEVICES];
    int n = 0;
    taskENTER_CRITICAL(&s_state_mux);
    for (int i = 0; i < MAX_HID_DEVICES; i++) {
        if (s_slots[i].handle && s_slots[i].kind == DEV_KIND_KEYBOARD) {
            targets[n++] = s_slots[i].handle;
        }
    }
    taskEXIT_CRITICAL(&s_state_mux);
    for (int i = 0; i < n; i++) {
        hid_class_request_set_report(targets[i], HID_REPORT_TYPE_OUTPUT, 0, &leds, 1);
    }
}

static void hid_evt_task(void *arg)
{
    (void)arg;
    host_evt_t evt;
    while (xQueueReceive(s_evt_queue, &evt, portMAX_DELAY) == pdTRUE) {
        if (evt.led_update) {
            kbd_leds_apply();
            continue;
        }
        if (evt.event == HID_HOST_DRIVER_EVENT_CONNECTED) {
            handle_device_connected(evt.handle);
        }
    }
}

/* ---- X-Input (Xbox 360 / 8BitDo) & USB device diagnostic client -------- */

static xinput_dev_t *xinput_find_by_addr(uint8_t addr)
{
    xinput_dev_t *res = NULL;
    taskENTER_CRITICAL(&s_state_mux);
    for (int i = 0; i < MAX_XINPUT_DEVS; i++) {
        if (s_xinput[i].in_use && s_xinput[i].dev_addr == addr) { res = &s_xinput[i]; break; }
    }
    taskEXIT_CRITICAL(&s_state_mux);
    return res;
}

static xinput_dev_t *xinput_find_by_hdl(usb_device_handle_t hdl)
{
    xinput_dev_t *res = NULL;
    taskENTER_CRITICAL(&s_state_mux);
    for (int i = 0; i < MAX_XINPUT_DEVS; i++) {
        if (s_xinput[i].in_use && s_xinput[i].dev_hdl == hdl) { res = &s_xinput[i]; break; }
    }
    taskEXIT_CRITICAL(&s_state_mux);
    return res;
}

/* Runs in the client task, and only once no transfer is in flight. */
static void xinput_release(xinput_dev_t *xd)
{
    taskENTER_CRITICAL(&s_state_mux);
    const uint8_t dev_addr = xd->dev_addr;
    usb_device_handle_t dev_hdl = xd->dev_hdl;
    const uint8_t intf_num = xd->intf_num;
    usb_transfer_t *xfer = xd->xfer;
    memset(xd, 0, sizeof(*xd));
    taskEXIT_CRITICAL(&s_state_mux);

    ESP_LOGI(TAG, "X-Input Gamepad released (addr=%u)", dev_addr);
    usb_host_interface_release(s_xinput_client, dev_hdl, intf_num);
    usb_host_transfer_free(xfer);
    usb_host_device_close(s_xinput_client, dev_hdl);
    gp_release_if_none();
    notify_splash_usb();
}

static void xinput_transfer_cb(usb_transfer_t *transfer)
{
    xinput_dev_t *xd = (xinput_dev_t *)transfer->context;
    if (!xd || !xd->in_use) return;
    xd->inflight = false;

    if (transfer->status == USB_TRANSFER_STATUS_COMPLETED && transfer->actual_num_bytes >= 14) {
        const uint8_t *d = transfer->data_buffer;
        /* Standard Xbox 360 / X-Input input report: type 0x00, len >= 0x14 */
        if (d[0] == 0x00 && d[1] >= 0x14) {
            const uint8_t dpad_raw = d[2];
            const uint8_t btn_hi   = d[3];
            const int16_t lx = (int16_t)((uint16_t)d[6] | ((uint16_t)d[7] << 8));
            const int16_t ly = (int16_t)((uint16_t)d[8] | ((uint16_t)d[9] << 8));

            uint8_t pdl0 = scale_axis_to_paddle(lx, -32768, 32767);
            /* X-Input Y is positive up; Apple //e paddle 1 is 0=up, 255=down */
            uint8_t pdl1 = scale_axis_to_paddle(-(int32_t)ly, -32767, 32768);

            if (dpad_raw & 0x01) pdl1 = 0;   /* Up */
            if (dpad_raw & 0x02) pdl1 = 255; /* Down */
            if (dpad_raw & 0x04) pdl0 = 0;   /* Left */
            if (dpad_raw & 0x08) pdl0 = 255; /* Right */

            uint8_t btns = 0;
            if (btn_hi & 0x10) btns |= Q2E_PKT_BTN_PB0; /* A -> PB0 */
            if (btn_hi & 0x20) btns |= Q2E_PKT_BTN_PB1; /* B -> PB1 */
            if (btn_hi & 0x40) btns |= Q2E_PKT_BTN_PB2; /* X -> PB2 */

            gp_publish(&xd->last_buttons, &xd->last_pdl0, &xd->last_pdl1, btns, pdl0, pdl1);
        }
    }

    if (xd->gone || transfer->status == USB_TRANSFER_STATUS_NO_DEVICE ||
        transfer->status == USB_TRANSFER_STATUS_CANCELED) {
        xinput_release(xd);
        return;
    }
    if (usb_host_transfer_submit(transfer) == ESP_OK) {
        xd->inflight = true;
    } else {
        xinput_release(xd);
    }
}

static void xinput_new_dev(uint8_t dev_addr)
{
    usb_device_handle_t dev_hdl = NULL;
    if (usb_host_device_open(s_xinput_client, dev_addr, &dev_hdl) != ESP_OK) return;

    const usb_device_desc_t *dev_desc = NULL;
    const usb_config_desc_t *cfg_desc = NULL;
    if (usb_host_get_device_descriptor(dev_hdl, &dev_desc) == ESP_OK && dev_desc) {
        ESP_LOGI(TAG, "USB device attached: addr=%u VID=0x%04X PID=0x%04X class=0x%02X",
                 dev_addr, dev_desc->idVendor, dev_desc->idProduct, dev_desc->bDeviceClass);
    }

    bool claimed_xinput = false;
    if (usb_host_get_active_config_descriptor(dev_hdl, &cfg_desc) == ESP_OK && cfg_desc) {
        int off = 0;
        const usb_standard_desc_t *cur = (const usb_standard_desc_t *)cfg_desc;
        while ((cur = usb_parse_next_descriptor_of_type(cur, cfg_desc->wTotalLength,
                                                        USB_B_DESCRIPTOR_TYPE_INTERFACE, &off)) != NULL) {
            const usb_intf_desc_t *intf = (const usb_intf_desc_t *)cur;
            ESP_LOGI(TAG, "  intf %u: class=0x%02X sub=0x%02X proto=0x%02X eps=%u",
                     intf->bInterfaceNumber, intf->bInterfaceClass,
                     intf->bInterfaceSubClass, intf->bInterfaceProtocol, intf->bNumEndpoints);

            if (!claimed_xinput &&
                intf->bInterfaceClass == 0xFF &&
                intf->bInterfaceSubClass == 0x5D &&
                intf->bInterfaceProtocol == 0x01) {
                /* Find Interrupt IN endpoint */
                for (int ep_i = 0; ep_i < intf->bNumEndpoints; ep_i++) {
                    int ep_off = off;
                    const usb_ep_desc_t *ep = usb_parse_endpoint_descriptor_by_index(
                        intf, ep_i, cfg_desc->wTotalLength, &ep_off);
                    if (ep && (ep->bEndpointAddress & 0x80) && ((ep->bmAttributes & 0x03) == 0x03)) {
                        xinput_dev_t *xd = NULL;
                        taskENTER_CRITICAL(&s_state_mux);
                        if (pads_connected_locked() == 0) {
                            for (int i = 0; i < MAX_XINPUT_DEVS; i++) {
                                if (!s_xinput[i].in_use) {
                                    xd = &s_xinput[i];
                                    memset(xd, 0, sizeof(*xd));
                                    xd->in_use = true;
                                    break;
                                }
                            }
                        }
                        taskEXIT_CRITICAL(&s_state_mux);
                        if (!xd) break;

                        if (usb_host_interface_claim(s_xinput_client, dev_hdl,
                                                     intf->bInterfaceNumber,
                                                     intf->bAlternateSetting) != ESP_OK) {
                            taskENTER_CRITICAL(&s_state_mux);
                            memset(xd, 0, sizeof(*xd));
                            taskEXIT_CRITICAL(&s_state_mux);
                            break;
                        }
                        usb_transfer_t *xfer = NULL;
                        const size_t xfer_sz = ep->wMaxPacketSize ? ep->wMaxPacketSize : 32;
                        if (usb_host_transfer_alloc(xfer_sz, 0, &xfer) != ESP_OK) {
                            usb_host_interface_release(s_xinput_client, dev_hdl, intf->bInterfaceNumber);
                            taskENTER_CRITICAL(&s_state_mux);
                            memset(xd, 0, sizeof(*xd));
                            taskEXIT_CRITICAL(&s_state_mux);
                            break;
                        }
                        taskENTER_CRITICAL(&s_state_mux);
                        xd->dev_addr  = dev_addr;
                        xd->dev_hdl   = dev_hdl;
                        xd->intf_num  = intf->bInterfaceNumber;
                        xd->ep        = ep->bEndpointAddress;
                        xd->xfer      = xfer;
                        xd->last_pdl0 = Q2E_PKT_PADDLE_CENTER;
                        xd->last_pdl1 = Q2E_PKT_PADDLE_CENTER;
                        taskEXIT_CRITICAL(&s_state_mux);

                        xfer->device_handle    = dev_hdl;
                        xfer->bEndpointAddress = ep->bEndpointAddress;
                        xfer->callback         = xinput_transfer_cb;
                        xfer->context          = xd;
                        xfer->num_bytes        = xfer_sz;

                        if (usb_host_transfer_submit(xfer) == ESP_OK) {
                            xd->inflight   = true;
                            claimed_xinput = true;
                            notify_splash_usb();
                            ESP_LOGI(TAG, "X-Input Gamepad active (addr=%u ep=0x%02X)",
                                     dev_addr, ep->bEndpointAddress);
                        } else {
                            usb_host_transfer_free(xfer);
                            usb_host_interface_release(s_xinput_client, dev_hdl, intf->bInterfaceNumber);
                            taskENTER_CRITICAL(&s_state_mux);
                            memset(xd, 0, sizeof(*xd));
                            taskEXIT_CRITICAL(&s_state_mux);
                        }
                        break;
                    }
                }
            }
        }
    }

    if (!claimed_xinput) {
        usb_host_device_close(s_xinput_client, dev_hdl);
    }
}

static void xinput_client_cb(const usb_host_client_event_msg_t *msg, void *arg)
{
    (void)arg;
    if (msg->event == USB_HOST_CLIENT_EVENT_NEW_DEV) {
        if (!xinput_find_by_addr(msg->new_dev.address)) {
            xinput_new_dev(msg->new_dev.address);
        }
    } else if (msg->event == USB_HOST_CLIENT_EVENT_DEV_GONE) {
        xinput_dev_t *xd = xinput_find_by_hdl(msg->dev_gone.dev_hdl);
        if (xd) {
            ESP_LOGI(TAG, "X-Input Gamepad disconnected (addr=%u)", xd->dev_addr);
            xd->gone = true;
            if (xd->inflight) {
                /* Cancel the pending transfer; its callback then calls xinput_release(). */
                usb_host_endpoint_halt(xd->dev_hdl, xd->ep);
                if (usb_host_endpoint_flush(xd->dev_hdl, xd->ep) != ESP_OK) {
                    ESP_LOGW(TAG, "X-Input endpoint flush failed (addr=%u)", xd->dev_addr);
                }
            } else {
                xinput_release(xd);
            }
        }
    }
}

static void xinput_client_task(void *arg)
{
    (void)arg;
    const usb_host_client_config_t cfg = {
        .is_synchronous    = false,
        .max_num_event_msg = 5,
        .async = {
            .client_event_callback = xinput_client_cb,
            .callback_arg          = NULL,
        },
    };
    if (usb_host_client_register(&cfg, &s_xinput_client) != ESP_OK) {
        ESP_LOGW(TAG, "xinput_client register failed");
        vTaskDelete(NULL);
        return;
    }
    while (true) {
        usb_host_client_handle_events(s_xinput_client, portMAX_DELAY);
    }
}

/* ---- VBUS fault monitor ------------------------------------------------- */

/* The TPS2051C limits current by itself; this only makes a trip visible (log + splash dot). */
static bool s_last_fault = false;

static void fault_timer_cb(void *arg)
{
    (void)arg;
    const bool fault = usb_host_fault_get();
    if (fault == s_last_fault) return;
    s_last_fault = fault;
    if (fault) ESP_LOGW(TAG, "Port 2 (J11) VBUS overcurrent fault");
    else       ESP_LOGI(TAG, "Port 2 (J11) VBUS fault cleared");
    notify_splash_usb();
}

/* ---- Public API -------------------------------------------------------- */

esp_err_t q2e_usb_host_start(void)
{
    if (s_initialized) return ESP_OK;

    TaskHandle_t tx_hdl = NULL;
    TaskHandle_t lib_hdl = NULL;
    TaskHandle_t evt_hdl = NULL;
    bool hid_installed = false;
    bool usb_installed = false;

    const esp_timer_create_args_t timer_args = {
        .callback = repeat_timer_cb,
        .name     = "usb_kbd_rep",
    };
    esp_err_t err = esp_timer_create(&timer_args, &s_repeat_timer);
    if (err != ESP_OK) goto fail;

    const esp_timer_create_args_t mouse_timer_args = {
        .callback = mouse_timer_cb,
        .name     = "usb_mouse",
    };
    err = esp_timer_create(&mouse_timer_args, &s_mouse_timer);
    if (err != ESP_OK) goto fail;

    s_tx_q = xQueueCreate(64, sizeof(tx_msg_t));
    if (!s_tx_q) { err = ESP_ERR_NO_MEM; goto fail; }
    if (xTaskCreatePinnedToCore(tx_task, "usb_tx", 3072, NULL, 4, &tx_hdl, 0) != pdPASS) {
        err = ESP_ERR_NO_MEM;
        goto fail;
    }

    s_evt_queue = xQueueCreate(16, sizeof(host_evt_t));
    if (!s_evt_queue) { err = ESP_ERR_NO_MEM; goto fail; }

    TaskHandle_t caller = xTaskGetCurrentTaskHandle();
    if (xTaskCreatePinnedToCore(usb_lib_task, "usb_lib", 4096, caller, 4, &lib_hdl, 0) != pdPASS) {
        err = ESP_ERR_NO_MEM;
        goto fail;
    }
    uint32_t install_res = ESP_FAIL;
    const BaseType_t got_notify = xTaskNotifyWait(0, UINT32_MAX, &install_res, pdMS_TO_TICKS(2000));
    if (got_notify != pdTRUE) {
        err = ESP_ERR_TIMEOUT;
        goto fail;
    }
    if (install_res != ESP_OK) {
        lib_hdl = NULL; /* usb_lib_task already deleted itself on failure */
        err = (esp_err_t)install_res;
        goto fail;
    }
    usb_installed = true;

    const hid_host_driver_config_t hid_cfg = {
        .create_background_task = true,
        .task_priority          = 5,
        .stack_size             = 4096,
        .core_id                = 0,
        .callback               = hid_driver_cb,
        .callback_arg           = NULL,
    };
    err = hid_host_install(&hid_cfg);
    if (err != ESP_OK) {
        ESP_LOGE(TAG, "hid_host_install failed: %s", esp_err_to_name(err));
        goto fail;
    }
    hid_installed = true;

    if (xTaskCreatePinnedToCore(hid_evt_task, "usb_hid_evt", 4096, NULL, 4, &evt_hdl, 0) != pdPASS) {
        err = ESP_ERR_NO_MEM;
        goto fail;
    }

    if (xTaskCreatePinnedToCore(xinput_client_task, "usb_xinput", 4096, NULL, 4, NULL, 0) != pdPASS) {
        err = ESP_ERR_NO_MEM;
        goto fail;
    }

    const esp_timer_create_args_t fault_args = {
        .callback = fault_timer_cb,
        .name     = "usb_fault",
    };
    esp_timer_handle_t fault_timer = NULL;
    if (esp_timer_create(&fault_args, &fault_timer) == ESP_OK) {
        esp_timer_start_periodic(fault_timer, 1000 * 1000);
    }

    s_initialized = true;
    ESP_LOGI(TAG, "USB HID + X-Input Host started (Port 2 J11, GPIO 19/20)");
    return ESP_OK;

fail:
    if (evt_hdl) vTaskDelete(evt_hdl);
    if (hid_installed) hid_host_uninstall();
    if (lib_hdl) vTaskDelete(lib_hdl);
    if (usb_installed) usb_host_uninstall();
    if (s_evt_queue) { vQueueDelete(s_evt_queue); s_evt_queue = NULL; }
    if (tx_hdl) vTaskDelete(tx_hdl);
    if (s_tx_q) { vQueueDelete(s_tx_q); s_tx_q = NULL; }
    if (s_mouse_timer) { esp_timer_delete(s_mouse_timer); s_mouse_timer = NULL; }
    if (s_repeat_timer) { esp_timer_delete(s_repeat_timer); s_repeat_timer = NULL; }
    return err;
}

void q2e_usb_host_get_status(q2e_usb_host_status_t *out)
{
    if (!out) return;
    memset(out, 0, sizeof(*out));
    out->initialized = s_initialized;
    taskENTER_CRITICAL(&s_state_mux);
    for (int i = 0; i < MAX_HID_DEVICES; i++) {
        if (!s_slots[i].handle) continue;
        if (s_slots[i].kind == DEV_KIND_KEYBOARD) out->keyboards++;
        else if (s_slots[i].kind == DEV_KIND_MOUSE) out->mice++;
        else if (s_slots[i].kind == DEV_KIND_GAMEPAD) out->gamepads++;
    }
    for (int i = 0; i < MAX_XINPUT_DEVS; i++) {
        if (s_xinput[i].in_use) out->gamepads++;
    }
    out->pdl0        = s_gp_pdl0;
    out->pdl1        = s_gp_pdl1;
    out->buttons     = s_gp_buttons;
    taskEXIT_CRITICAL(&s_state_mux);
    out->kbd_reports = s_kbd_reports;
    out->kbd_nz      = s_kbd_nz;
    out->kbd_last_kc = s_kbd_last_kc;
}
