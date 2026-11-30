// a2_dbg.c -- see a2_dbg.h.  Commands are queued with the other raw SPI packets
// (a2_send_raw_packet); the reply is read from the last telemetry frame.
//
// The release image (-DQ2E_DEBUGGER not set) compiles none of this: its
// gateware has no debug_ctrl block to answer, so the whole translation unit is
// empty.
#include "a2_dbg.h"
#include "a2_web_input.h"
#include "q2e_protocol.h"

#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/semphr.h"
#include <string.h>

#ifdef Q2E_DEBUGGER

#define DBG_TIMEOUT_MS 500
#define DBG_POLL_MS    10
#define DBG_DBG(i)     (Q2E_TEL_OFF_CAP_DATA_START + (i))

static StaticSemaphore_t s_dbg_mux_buf;
static SemaphoreHandle_t s_dbg_mux;
static portMUX_TYPE s_dbg_init_mux = portMUX_INITIALIZER_UNLOCKED;

static void dbg_lock(void)
{
    if (!s_dbg_mux) {
        portENTER_CRITICAL(&s_dbg_init_mux);
        if (!s_dbg_mux) s_dbg_mux = xSemaphoreCreateMutexStatic(&s_dbg_mux_buf);
        portEXIT_CRITICAL(&s_dbg_init_mux);
    }
    xSemaphoreTake(s_dbg_mux, portMAX_DELAY);
}

static void dbg_unlock(void)
{
    xSemaphoreGive(s_dbg_mux);
}

static inline TickType_t dbg_poll_ticks(void)
{
    const TickType_t ticks = pdMS_TO_TICKS(DBG_POLL_MS);
    return ticks ? ticks : 1;
}

static bool frame_get(uint8_t f[Q2E_SPI_FRAME_LEN])
{
    if (!a2_last_frame_get(f)) return false;
    // The window is only the debug stream while q2e has selected it.
    return (f[Q2E_TEL_OFF_CAP_DBG_FLAGS] & Q2E_TEL_CAPF_DBG_SEL) != 0;
}

static uint8_t frame_seq(const uint8_t *f)
{
    return f[DBG_DBG(Q2E_TEL_DBG_SEQ)];
}

static uint8_t frame_status(const uint8_t *f)
{
    return f[DBG_DBG(Q2E_TEL_DBG_STATUS)];
}

static esp_err_t send_cmd(uint8_t op, const uint8_t *b, size_t n)
{
    uint8_t f[16];
    if (n > 12) return ESP_ERR_INVALID_SIZE;
    f[0] = op;
    if (n) memcpy(&f[1], b, n);
    return a2_send_raw_packet(f, n + 1);
}

// The sequence number before the command; returns false when the telemetry
// window was not yet in debug mode (so any subsequent frame with DBG_SEL set
// is accepted without false-matching seq0 == 0).
static bool seq_before(uint8_t *seq_out)
{
    uint8_t f[Q2E_SPI_FRAME_LEN];
    if (!frame_get(f)) {
        *seq_out = 0;
        return false;
    }
    *seq_out = frame_seq(f);
    return true;
}

static bool frame_is_new(const uint8_t *f, bool had_seq, uint8_t seq0)
{
    return !had_seq || frame_seq(f) != seq0;
}

// Wait for a post-command frame and test its status.  `want`/`mask` are the
// usual bit test: (status & mask) == want.
static esp_err_t wait_status(bool had_seq, uint8_t seq0, uint8_t mask, uint8_t want, int timeout_ms,
                             uint8_t *status_out)
{
    for (int t = 0; t < timeout_ms; t += DBG_POLL_MS) {
        vTaskDelay(dbg_poll_ticks());
        uint8_t f[Q2E_SPI_FRAME_LEN];
        if (!frame_get(f) || !frame_is_new(f, had_seq, seq0)) continue;
        const uint8_t st = frame_status(f);
        if ((st & mask) == want) {
            if (status_out) *status_out = st;
            return ESP_OK;
        }
    }
    return ESP_ERR_TIMEOUT;
}

esp_err_t a2_dbg_halt(void)
{
    dbg_lock();
    const uint8_t b = 0;
    uint8_t s0 = 0;
    const bool had_seq = seq_before(&s0);
    esp_err_t e = send_cmd(Q2E_CMD_DBG_HALT, &b, 1);
    if (e == ESP_OK) {
        // Peek/poke only work once the FSM has parked (bus master), not merely
        // when RDY went low.
        e = wait_status(had_seq, s0, Q2E_TEL_DBG_ST_HALTED | Q2E_TEL_DBG_ST_PARKED,
                        Q2E_TEL_DBG_ST_HALTED | Q2E_TEL_DBG_ST_PARKED, DBG_TIMEOUT_MS, NULL);
    }
    dbg_unlock();
    return e;
}

esp_err_t a2_dbg_cont(void)
{
    dbg_lock();
    const uint8_t b = 0;
    uint8_t s0 = 0;
    const bool had_seq = seq_before(&s0);
    esp_err_t e = send_cmd(Q2E_CMD_DBG_CONT, &b, 1);
    if (e == ESP_OK) {
        // Both the RDY halt and the parked bus-master state must be gone.
        e = wait_status(had_seq, s0, Q2E_TEL_DBG_ST_HALTED | Q2E_TEL_DBG_ST_PARKED, 0, DBG_TIMEOUT_MS, NULL);
    }
    dbg_unlock();
    return e;
}

esp_err_t a2_dbg_step(bool cycle)
{
    dbg_lock();
    const uint8_t b = cycle ? 1 : 0;
    uint8_t s0 = 0;
    const bool had_seq = seq_before(&s0);
    esp_err_t e = send_cmd(Q2E_CMD_DBG_STEP, &b, 1);
    if (e != ESP_OK) {
        dbg_unlock();
        return e;
    }
    // A step releases for one instruction/cycle and then halts again.  The
    // status can still read HALTED in the frame that carries the new sequence,
    // so let the step run first and then require HALTED.
    vTaskDelay(pdMS_TO_TICKS(20));
    uint8_t f[Q2E_SPI_FRAME_LEN];
    e = ESP_ERR_TIMEOUT;
    for (int t = 0; t < DBG_TIMEOUT_MS; t += DBG_POLL_MS) {
        if (frame_get(f) && frame_is_new(f, had_seq, s0) &&
            (frame_status(f) & Q2E_TEL_DBG_ST_HALTED)) {
            e = ESP_OK;
            break;
        }
        vTaskDelay(dbg_poll_ticks());
    }
    dbg_unlock();
    return e;
}

esp_err_t a2_dbg_status(uint8_t *status, uint16_t *pc)
{
    dbg_lock();
    uint8_t f[Q2E_SPI_FRAME_LEN];
    if (!frame_get(f)) {
        dbg_unlock();
        return ESP_ERR_INVALID_STATE;
    }
    if (status) *status = frame_status(f);
    if (pc) *pc = ((uint16_t)f[DBG_DBG(Q2E_TEL_DBG_PC_HI)] << 8) |
                   (uint16_t)f[DBG_DBG(Q2E_TEL_DBG_PC_LO)];
    dbg_unlock();
    return ESP_OK;
}

bool a2_dbg_halted(void)
{
    uint8_t st = 0;
    if (a2_dbg_status(&st, NULL) != ESP_OK) return false;
    return (st & (Q2E_TEL_DBG_ST_HALTED | Q2E_TEL_DBG_ST_PARKED)) != 0;
}

esp_err_t a2_dbg_peek(uint16_t addr, uint8_t bank, uint8_t len, uint8_t *out, uint8_t *got)
{
    if (!out || len == 0 || len > 16) return ESP_ERR_INVALID_ARG;
    dbg_lock();
    const uint8_t b[4] = { (uint8_t)(addr & 0xFF), (uint8_t)(addr >> 8), bank, len };
    uint8_t s0 = 0;
    const bool had_seq = seq_before(&s0);
    esp_err_t e = send_cmd(Q2E_CMD_DBG_PEEK, b, sizeof b);
    if (e != ESP_OK) {
        dbg_unlock();
        return e;
    }

    e = ESP_ERR_TIMEOUT;
    for (int t = 0; t < DBG_TIMEOUT_MS; t += DBG_POLL_MS) {
        vTaskDelay(dbg_poll_ticks());
        uint8_t f[Q2E_SPI_FRAME_LEN];
        if (!frame_get(f) || !frame_is_new(f, had_seq, s0)) continue;
        if (f[DBG_DBG(Q2E_TEL_DBG_PEEK_LEN)] < len) continue;
        memcpy(out, &f[DBG_DBG(Q2E_TEL_DBG_PEEK)], len);
        if (got) *got = len;
        e = ESP_OK;
        break;
    }
    dbg_unlock();
    return e;
}

esp_err_t a2_dbg_poke(uint16_t addr, uint8_t bank, uint8_t len, const uint8_t *data)
{
    if (!data || len == 0 || len > 8) return ESP_ERR_INVALID_ARG;
    dbg_lock();
    uint8_t b[12] = { (uint8_t)(addr & 0xFF), (uint8_t)(addr >> 8), bank, len };
    for (int i = 0; i < 8; i++) b[4 + i] = i < len ? data[i] : 0;
    uint8_t s0 = 0;
    const bool had_seq = seq_before(&s0);
    esp_err_t e = send_cmd(Q2E_CMD_DBG_POKE, b, sizeof b);
    if (e == ESP_OK) {
        // The DMA is 8 parked cycles; a frame with the new sequence means the
        // command landed, and the short settle covers the writes themselves.
        e = wait_status(had_seq, s0, 0, 0, DBG_TIMEOUT_MS, NULL);
        if (e == ESP_OK) vTaskDelay(pdMS_TO_TICKS(10));
    }
    dbg_unlock();
    return e;
}

esp_err_t a2_dbg_regs(uint16_t *pc, uint8_t regs[8], uint8_t *regs_base)
{
    if (!regs) return ESP_ERR_INVALID_ARG;
    dbg_lock();
    const uint8_t b = 0;
    uint8_t s0 = 0;
    const bool had_seq = seq_before(&s0);
    esp_err_t e = send_cmd(Q2E_CMD_DBG_REGS, &b, 1);
    if (e != ESP_OK) {
        dbg_unlock();
        return e;
    }

    e = ESP_ERR_TIMEOUT;
    for (int t = 0; t < DBG_TIMEOUT_MS; t += DBG_POLL_MS) {
        vTaskDelay(dbg_poll_ticks());
        uint8_t f[Q2E_SPI_FRAME_LEN];
        if (!frame_get(f) || !frame_is_new(f, had_seq, s0)) continue;
        // The page-1 image only exists after a breakpoint trampoline catch.
        if (!(frame_status(f) & Q2E_TEL_DBG_ST_TRAMP)) {
            e = ESP_ERR_NOT_SUPPORTED;
            break;
        }
        memcpy(regs, &f[DBG_DBG(Q2E_TEL_DBG_REGS)], 8);
        if (regs_base) *regs_base = f[DBG_DBG(Q2E_TEL_DBG_REGS_BASE)];
        if (pc) *pc = ((uint16_t)f[DBG_DBG(Q2E_TEL_DBG_PC_HI)] << 8) |
                       (uint16_t)f[DBG_DBG(Q2E_TEL_DBG_PC_LO)];
        e = ESP_OK;
        break;
    }
    dbg_unlock();
    return e;
}

esp_err_t a2_dbg_bp_set(uint8_t slot, uint16_t addr, bool sync_only, bool rwb)
{
    if (slot > 3) return ESP_ERR_INVALID_ARG;
    dbg_lock();
    const uint8_t b[4] = {
        slot,
        (uint8_t)(addr & 0xFF),
        (uint8_t)(addr >> 8),
        (uint8_t)((sync_only ? 0x02 : 0x00) | (rwb ? 0x01 : 0x00))
    };
    uint8_t s0 = 0;
    const bool had_seq = seq_before(&s0);
    esp_err_t e = send_cmd(Q2E_CMD_DBG_BP_SET, b, sizeof b);
    if (e == ESP_OK) {
        e = wait_status(had_seq, s0, 0, 0, DBG_TIMEOUT_MS, NULL);
    }
    dbg_unlock();
    return e;
}

esp_err_t a2_dbg_bp_clr(uint8_t slot)
{
    if (slot > 3 && slot != 0xFF) return ESP_ERR_INVALID_ARG;
    dbg_lock();
    uint8_t s0 = 0;
    const bool had_seq = seq_before(&s0);
    esp_err_t e = send_cmd(Q2E_CMD_DBG_BP_CLR, &slot, 1);
    if (e == ESP_OK) {
        e = wait_status(had_seq, s0, 0, 0, DBG_TIMEOUT_MS, NULL);
    }
    dbg_unlock();
    return e;
}

#endif /* Q2E_DEBUGGER: no a2_dbg_* symbols in the release image */
