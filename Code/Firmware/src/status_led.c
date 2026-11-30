/*
 * status_led - Status NeoPixel LED2 (WS2812C-2427) driver, GPIO 17 (FR6.4).
 *
 * LED2 sits behind the inverting NPN Q11, so the RMT stream is emitted
 * inverted on the pad (flags.invert_out) at the default idle-low end of
 * transmission (flags.eot_level = 0): the pad idles high, Q11 conducts, and
 * DIN idles low between frames, as the WS2812 requires (R85 pulls DIN up to
 * +5V_MAIN, so idle-low means Q11 conducting, not the pad floating).
 */
#include "status_led.h"

#include "boards_pins.h"
#include "driver/rmt_tx.h"
#include "esp_check.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "soc/soc_caps.h"

static const char *TAG = "copper_led";

/* The pad is PIN_STATUS_LED (boards_pins.h, GPIO 17); the pin map is the SSOT. */
#define RMT_RESOLUTION_HZ (10 * 1000 * 1000) /* 10 MHz: one tick = 100 ns */

/* WS2812C bit timings in 100 ns ticks, PRE-DISTORTED for the Q11 storage
 * delay (saturated MMBT3904, t_s ~= 150-300 ns): DIN high pulses are the pad
 * high time MINUS t_s, so the pad emits wider highs. At DIN with t_s=250 ns
 * the frames land on datasheet nominal (T0H 0.3, T0L 0.9, T1H 0.6, T1L 0.6
 * us; windows: T0H 220-380, T0L/T1L 580-1000, T1H 580-1000 ns). */
#define WS2812_T0H_TICKS 5 /* 0.50 us pad -> ~0.25 us at DIN */
#define WS2812_T0L_TICKS 9 /* 0.90 us */
#define WS2812_T1H_TICKS 9 /* 0.90 us pad -> ~0.65 us at DIN */
#define WS2812_T1L_TICKS 6 /* 0.60 us */

#define LED_TICK_MS 50 /* pattern service period (20 Hz) */

static rmt_channel_handle_t s_chan;
static rmt_encoder_handle_t s_encoder;
static TaskHandle_t s_task;             /* one pattern task, however often start() is called */
/* Payload must stay valid until the transmission completes; static keeps the
 * frame in internal RAM as the RMT driver requires. */
static uint8_t s_grb[3];

/* ---- FR6.4 state table ------------------------------------------------ */

typedef struct { uint8_t r, g, b; } rgb_t;

/* Bench intensity: 50 % of the earlier bring-up boost (~16-20 % of full
 * scale). PRD FR6.4 production target is 10-15 % (16-32 of 255); halve these
 * again for final release. White is never used. */
static const rgb_t k_state_colors[] = {
    [LED_STATE_BOOT]     = {  0,  0, 40 }, /* blue, steady dim */
    [LED_STATE_LOADING]  = { 50, 32,  0 }, /* amber */
    [LED_STATE_READY]    = {  0, 40,  0 }, /* green */
    [LED_STATE_FAULT]    = { 40,  0,  0 }, /* red, steady */
    [LED_STATE_FPGA_ERR] = { 40,  0,  0 }, /* red, fast blink */
    [LED_STATE_UPDATE]   = { 40,  0, 40 }, /* magenta, fast blink */
    [LED_STATE_WIFI_JOINING] = {  0, 40, 40 }, /* cyan, breathing */
};

static volatile status_led_state_t s_state = LED_STATE_BOOT;

void status_led_set_state(status_led_state_t state)
{
    if ((size_t)state < sizeof(k_state_colors) / sizeof(k_state_colors[0])) {
        s_state = state;
    }
}

status_led_state_t status_led_get_state(void)
{
    return s_state;
}

/* One 50 ms tick of the FR6.4 pattern for the current state: brightness
 * multiplier 0..100 %. */
static uint8_t led_pattern_mult(status_led_state_t state, uint32_t t_ms)
{
    switch (state) {
    case LED_STATE_LOADING:                                    /* slow blink 1 Hz */
        return ((t_ms % 1000) < 500) ? 100 : 0;
    case LED_STATE_FPGA_ERR:                                   /* fast blink 4 Hz */
    case LED_STATE_UPDATE:
        return ((t_ms % 250) < 125) ? 100 : 0;
    case LED_STATE_WIFI_JOINING: {                             /* slow breathing */
        uint32_t ph = (t_ms % 2000) / 100; /* 0..19 */
        return (uint8_t)((ph <= 10) ? ph * 10 : (20 - ph) * 10);
    }
    case LED_STATE_BOOT:                                       /* steady */
    case LED_STATE_READY:
    case LED_STATE_FAULT:
    default:
        return 100;
    }
}

static void led_task(void *arg)
{
    uint32_t t_ms = 0;
    int last_r = -1, last_g = -1, last_b = -1;
    for (;;) {
        status_led_state_t state = s_state;
        const rgb_t *c = &k_state_colors[state];
        uint8_t mult = led_pattern_mult(state, t_ms);
        uint8_t r = (mult > 0) ? (uint8_t)(c->r * mult / 100) : 0;
        uint8_t g = (mult > 0) ? (uint8_t)(c->g * mult / 100) : 0;
        uint8_t b = (mult > 0) ? (uint8_t)(c->b * mult / 100) : 0;
        if (r != last_r || g != last_g || b != last_b) {
            status_led_set_rgb(r, g, b);
            last_r = r;
            last_g = g;
            last_b = b;
        }
        vTaskDelay(pdMS_TO_TICKS(LED_TICK_MS));
        t_ms = (t_ms + LED_TICK_MS) % 2000;
    }
}

void status_led_start(void)
{
    if (s_task) return;                 /* a second call created a second task on the same buffer */
    BaseType_t ok = xTaskCreate(led_task, "status_led", 3072, NULL, 5, &s_task);
    if (ok != pdPASS) {
        ESP_LOGE(TAG, "failed to create pattern task");
        s_task = NULL;
    }
}

/* ---- RMT / WS2812 low level ------------------------------------------- */

esp_err_t status_led_init(void)
{
    rmt_tx_channel_config_t chan_cfg = {
        .gpio_num = PIN_STATUS_LED,
        .clk_src = RMT_CLK_SRC_DEFAULT,
        .resolution_hz = RMT_RESOLUTION_HZ,
        .mem_block_symbols = SOC_RMT_MEM_WORDS_PER_CHANNEL, /* 48 on the S3 */
        .trans_queue_depth = 4,
        .flags.invert_out = true, /* Q11 inverts: emit the WS2812 stream negated */
    };
    ESP_RETURN_ON_ERROR(rmt_new_tx_channel(&chan_cfg, &s_chan), TAG, "new tx channel");

    rmt_bytes_encoder_config_t enc_cfg = {
        .bit0 = {
            .level0 = 1, .duration0 = WS2812_T0H_TICKS,
            .level1 = 0, .duration1 = WS2812_T0L_TICKS,
        },
        .bit1 = {
            .level0 = 1, .duration0 = WS2812_T1H_TICKS,
            .level1 = 0, .duration1 = WS2812_T1L_TICKS,
        },
        .flags.msb_first = true,
    };
    const esp_err_t eenc = rmt_new_bytes_encoder(&enc_cfg, &s_encoder);
    if (eenc != ESP_OK) {
        rmt_del_channel(s_chan);        /* was leaked on this path */
        s_chan = NULL;
        ESP_LOGE(TAG, "new bytes encoder: %s", esp_err_to_name(eenc));
        return eenc;
    }

    const esp_err_t een = rmt_enable(s_chan);
    if (een != ESP_OK) {
        rmt_del_encoder(s_encoder);
        s_encoder = NULL;
        rmt_del_channel(s_chan);
        s_chan = NULL;
        ESP_LOGE(TAG, "enable tx channel: %s", esp_err_to_name(een));
        return een;
    }
    return ESP_OK;
}

esp_err_t status_led_set_rgb(uint8_t r, uint8_t g, uint8_t b)
{
    if (!s_chan || !s_encoder) return ESP_ERR_INVALID_STATE;
    s_grb[0] = g; /* WS2812 latches pixels in GRB order */
    s_grb[1] = r;
    s_grb[2] = b;

    rmt_transmit_config_t tx_cfg = {
        .loop_count = 0,
        .flags.eot_level = 0, /* idle low before inversion -> DIN low between frames */
    };
    ESP_RETURN_ON_ERROR(rmt_transmit(s_chan, s_encoder, s_grb, sizeof(s_grb), &tx_cfg),
                        TAG, "transmit");
    /* Bounded: an unbounded wait here hung the LED task for good if the channel
     * ever stopped retiring transmissions, freezing the pattern mid-blink.
     * The timeout is in ms, not ticks: pdMS_TO_TICKS(50) at 100 Hz made it 5 ms,
     * which the driver turned into 0 ticks, so every frame "timed out". */
    const esp_err_t e = rmt_tx_wait_all_done(s_chan, 50);
    if (e != ESP_OK) ESP_LOGW(TAG, "wait all done: %s (skipping this frame)", esp_err_to_name(e));
    return ESP_OK;
}
