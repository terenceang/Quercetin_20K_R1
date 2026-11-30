/*
 * fpga_serial - FPGA SRAM load over the serial console (see fpga_serial.h).
 *
 * Protocol (lines at the console baud, 115200):
 *   PC  -> "FPGA_SRAM <bytes> <crc32 hex> <checksum hex> <baud>\n"
 *   ESP -> "FPGA_SRAM READY\n", then both switch to <baud>
 *   PC  -> <bytes> raw: the .fs bits packed MSB first
 *   ESP    switches back to 115200 (PC does the same once sent), checks the
 *          CRC32, loads the SRAM through JTAG (JP1 1-2), then
 *   ESP -> "FPGA_SRAM OK\n" or "FPGA_SRAM FAIL <reason>\n"
 * "FPGA_FLASH ..." is the same exchange but writes the SOM config flash
 * (persistent) instead of the SRAM.
 * The data waits in PSRAM, so the JTAG load never races the serial link.
 */
#include <inttypes.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include "splash_store.h"
#include "fpga_serial.h"
#include "fpga_jtag.h"
#include "selftest.h"
#include "boards_pins.h"
#include "rtc_test.h"
#include "a2_web_input.h"
#include "ssc_modem.h"
#include "printer.h"
#include "usb_host.h"
#include "board_cfg.h"
#include "a2_screencap.h"
#include "copper_log.h"
extern void copper_log_silence_push(void);
extern void copper_log_silence_pop(void);
#include "a2_api.h"
#include "a2_live.h"
#include "miniz.h"
#include "a2_disk.h"
#ifdef Q2E_DEBUGGER
#include "a2_dbg.h"
#endif
#include "copper_defaults.h"
#include "q2e_protocol.h"
#include "q2e_video.h"
#include <dirent.h>
#include "driver/uart.h"
#include "fw_version.h"
#include "esp_heap_caps.h"
#include "esp_timer.h"
#include <sys/unistd.h>
#include <sys/stat.h>
#include "esp_wifi.h"
#include "wifi_ntp.h"
#include "esp_netif.h"
#include "esp_log.h"
#include "esp_rom_crc.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#define CONSOLE_BAUD COPPER_CONSOLE_BAUD
#define MAX_BYTES    (2 * 1024 * 1024)      /* GW2A-18 bitstreams are ~0.6 MB */

static const char *TAG = "copper_cli";

/* Every rate a host can name goes through baud_ok() first.  A bare `0` used to
 * reach uart_set_baudrate() (and, failing that, the divide in packet_wait_ms)
 * and trap the CPU from a console line. */
#define CONSOLE_BAUD_MIN 1200u
#define CONSOLE_BAUD_MAX 4000000u

static bool baud_ok(uint32_t baud)
{
    return baud >= CONSOLE_BAUD_MIN && baud <= CONSOLE_BAUD_MAX;
}

static void set_baud(uint32_t baud)
{
    if (!baud_ok(baud)) baud = CONSOLE_BAUD;
    fflush(stdout);
    uart_wait_tx_done(UART_NUM_0, pdMS_TO_TICKS(200));
    vTaskDelay(pdMS_TO_TICKS(20));
    if (uart_set_baudrate(UART_NUM_0, baud) != ESP_OK) {
        ESP_LOGE(TAG, "uart_set_baudrate(%u) refused: back to %u", (unsigned)baud, (unsigned)CONSOLE_BAUD);
        uart_set_baudrate(UART_NUM_0, CONSOLE_BAUD);
    }
}

/* Back to the console rate with the receiver emptied.  The tail of a host's
 * high-baud stream must not be parsed as console input: a mangled fragment could
 * become a command (an unrecognised line is ignored; only `type` reaches the //e). */
static void restore_console(void)
{
    set_baud(CONSOLE_BAUD);
    uint8_t sink[64];
    while (uart_read_bytes(UART_NUM_0, sink, sizeof sink, pdMS_TO_TICKS(20)) > 0) { }
    uart_flush_input(UART_NUM_0);
}

/* One protocol line back to the PC, flushed so it goes out before any
 * baud-rate change. */
#define REPLY(...) do { printf(__VA_ARGS__); fflush(stdout); } while (0)

/* A FPGA_SRAM/FPGA_FLASH transfer owns the FPGA: the CPU is legitimately held
 * and the design is unconfigured for part of it, so main.c's reload watchdog
 * must not restart Copper and abort the transfer. */
static volatile bool s_fpga_busy;

bool fpga_serial_busy(void)
{
    return s_fpga_busy;
}

void fpga_serial_set_busy(bool busy)
{
    s_fpga_busy = busy;
}

static void handle(const char *kw, unsigned len, uint32_t crc, uint32_t sum, uint32_t baud)
{
    const bool flash = !strcmp(kw, "FPGA_FLASH");
    uint32_t id;
    if (fpga_jtag_read_idcode(&id) != ESP_OK) {
        REPLY("%s FAIL no IDCODE (%08" PRIX32 "): JP1 on 1-2? SOM seated?\n", kw, id);
        return;
    }
    if (len == 0 || len > MAX_BYTES) {
        REPLY("%s FAIL bad length %u\n", kw, len);
        return;
    }
    if (!baud_ok(baud)) {
        REPLY("%s FAIL bad baud %u (1200 to 4000000)\n", kw, (unsigned)baud);
        return;
    }
    uint8_t *buf = heap_caps_malloc(len, MALLOC_CAP_SPIRAM);
    if (!buf) {
        REPLY("%s FAIL no PSRAM for %u bytes\n", kw, len);
        return;
    }

    REPLY("%s READY\n", kw);
    set_baud(baud);
    size_t got = 0;
    while (got < len) {
        int n = uart_read_bytes(UART_NUM_0, buf + got, len - got, pdMS_TO_TICKS(3000));
        if (n <= 0) break;                       /* 3 s silence: give up */
        got += n;
    }
    vTaskDelay(pdMS_TO_TICKS(200));              /* PC switches back meanwhile */
    restore_console();

    uint32_t c = esp_rom_crc32_le(0, buf, got);
    if (got != len || c != crc) {
        REPLY("%s FAIL transfer: %u of %u bytes, crc32 %08" PRIX32 " (want %08" PRIX32 ")\n",
              kw, (unsigned)got, len, c, crc);
    } else {
        const esp_err_t e = flash ? fpga_jtag_write_flash_bin(buf, len) : fpga_jtag_load_sram_bin(buf, len, sum);
        REPLY(e == ESP_OK ? "%s OK\n" :
              e == ESP_ERR_INVALID_ARG ? "%s FAIL not a GW2A-18 bitstream (nothing touched)\n" :
              "%s FAIL JTAG (see the fpga_jtag log lines)\n", kw);
    }
    heap_caps_free(buf);
}

/* ---- Files, a checked packet at a time ----
 * The CH340 can lose a USB packet and nothing can pause either end, so:
 *   packet:   offset u32 LE, crc32 of offset + data u32 LE, up to FILE_PACKET bytes
 *   download: the PC sends 'R' offset ~offset; we send that packet
 *   upload:   the PC sends a packet; we answer 'A' next ~next
 * A lost or damaged packet or answer only costs asking again.  tools/q2e_transfer.py
 * and Web/src/transfer.js are the other end. */
#define FILE_PACKET 4096

/* As long as a whole packet could take there and back, and a moment more. */
static uint32_t packet_wait_ms(uint32_t baud)
{
    if (!baud) baud = CONSOLE_BAUD;           /* never divide by zero, whatever the caller */
    return 2 * (FILE_PACKET + 8) * 10 * 1000 / baud + 100;
}

/* A bad packet: whatever is left of it is not the start of the next one. */
static void drain_input(uint8_t *chunk)
{
    while (uart_read_bytes(UART_NUM_0, chunk, FILE_PACKET, pdMS_TO_TICKS(20)) > 0) { }
}

static uint8_t *file_chunk(void)
{
    uint8_t *chunk = heap_caps_malloc(FILE_PACKET, MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
    return chunk ? chunk : malloc(FILE_PACKET);
}

static void handle_file_read(const char *path, uint32_t baud)
{
    uint8_t *chunk = file_chunk();
    if (!chunk) {
        REPLY("FILE_READ FAIL no memory\n");
        return;
    }
    FILE *f = fopen(path, "rb");
    if (!f) {
        free(chunk);
        REPLY("FILE_READ FAIL open\n");
        return;
    }

    fseek(f, 0, SEEK_END);
    const long end = ftell(f);
    if (end < 0) {
        fclose(f);
        free(chunk);
        REPLY("FILE_READ FAIL seek\n");
        return;
    }
    const size_t size = end;

    copper_log_silence_push();                /* before READY: from here every byte is a packet */
    REPLY("FILE_READ READY %u\n", (unsigned)size);
    set_baud(baud);

    uint32_t c = 0;                           /* of the whole file, sent with OK */
    size_t summed = 0;

    const uint32_t linger = 3 * packet_wait_ms(baud);
    bool sent_last = size == 0, read_failed = false;
    for (;;) {
        uint8_t req[9];
        /* Sent it all: stay a moment, in case the last packet was lost. */
        int n = uart_read_bytes(UART_NUM_0, req, sizeof req, pdMS_TO_TICKS(sent_last ? linger : 5000));
        if (n <= 0) break;
        uint32_t off, inv;
        memcpy(&off, req + 1, 4);
        memcpy(&inv, req + 5, 4);
        if (n != sizeof req || req[0] != 'R' || inv != ~off || off >= size) {
            drain_input(chunk);
            continue;
        }
        const size_t want = size - off < FILE_PACKET ? size - off : FILE_PACKET;
        if (fseek(f, off, SEEK_SET) != 0 || fread(chunk, 1, want, f) != want) {
            read_failed = true;
            break;
        }
        if (off == summed) {                  /* otherwise a repeat */
            c = esp_rom_crc32_le(c, chunk, want);
            summed += want;
        }
        const uint32_t sum = esp_rom_crc32_le(esp_rom_crc32_le(0, req + 1, 4), chunk, want);
        uint8_t head[8];
        memcpy(head, &off, 4);
        memcpy(head + 4, &sum, 4);
        uart_write_bytes(UART_NUM_0, head, sizeof head);
        uart_write_bytes(UART_NUM_0, chunk, want);
        if (off + want >= size) sent_last = true;
    }
    fclose(f);
    free(chunk);

    restore_console();
    copper_log_silence_pop();
    if (read_failed) REPLY("FILE_READ FAIL reading the card\n");
    else if (!sent_last) REPLY("FILE_READ FAIL the PC went quiet\n");
    else REPLY("FILE_READ OK %08" PRIX32 "\n", c);
}

/* "FILE_READ <path> [baud]", read from the end: the path may hold spaces.
 * 1 = parsed, 0 = not this command, -1 = this command but malformed. */
static int parse_file_read(const char *line, char *path, size_t path_size, uint32_t *baud)
{
    if (strncmp(line, "FILE_READ ", 10) != 0) return 0;
    const char *start = line + 10;
    size_t len = strlen(start);
    const char *last = strrchr(start, ' ');
    if (last && last[1]) {
        char *end = NULL;
        const unsigned long v = strtoul(last + 1, &end, 10);
        /* Only a trailing number that is a real rate is a rate; "Set 2024" is a name. */
        if (end && *end == '\0' && baud_ok((uint32_t)v)) {
            *baud = (uint32_t)v;
            len = (size_t)(last - start);
        }
    }
    if (!len || len >= path_size) return -1;
    memcpy(path, start, len);
    path[len] = '\0';
    return 1;
}

/* "FILE_WRITE <path> <len> <crc hex> <baud>", read from the end: the path may hold spaces.
 * Every field is checked: a typo used to become len 0 / crc 0 / baud 0, which created a
 * zero-length file and reported OK over the old one. */
static int parse_file_write(const char *line, char *path, size_t path_size,
                            unsigned *len, uint32_t *crc, uint32_t *baud)
{
    if (strncmp(line, "FILE_WRITE ", 11) != 0) return 0;
    const size_t body_len = strlen(line + 11);
    char tmp[256];
    if (body_len == 0 || body_len >= sizeof tmp) return -1;
    memcpy(tmp, line + 11, body_len + 1);
    char *f[3];
    for (int i = 0; i < 3; i++) {
        f[i] = strrchr(tmp, ' ');
        if (!f[i]) return -1;
        *f[i]++ = '\0';
    }
    const size_t plen = strlen(tmp);
    if (plen == 0 || plen >= path_size) return -1;
    char *end = NULL;
    const unsigned long b = strtoul(f[0], &end, 10);
    if (!end || *end || !baud_ok((uint32_t)b)) return -1;
    const unsigned long c = strtoul(f[1], &end, 16);
    if (!end || *end) return -1;
    const unsigned long l = strtoul(f[2], &end, 10);
    if (!end || *end || l > MAX_BYTES) return -1;
    memcpy(path, tmp, plen + 1);
    *baud = (uint32_t)b;
    *crc  = (uint32_t)c;
    *len  = (unsigned)l;
    return 1;
}

static void handle_file_write(const char *path, unsigned len, uint32_t crc, uint32_t baud)
{
    /* ROM uploads (flash_bundle.py) can arrive before the boot has mounted it. */
    if (!strncmp(path, "/spiffs/", 8) && !splash_store_init()) {
        REPLY("FILE_WRITE FAIL SPIFFS did not mount\n");
        return;
    }
    /* Write-back would save the old disk's changes into the new file. */
    if (a2_disk_path_mounted(path)) {
        REPLY("FILE_WRITE FAIL that disk is in a drive: eject it first\n");
        return;
    }
    uint8_t *chunk = file_chunk();
    if (!chunk) {
        REPLY("FILE_WRITE FAIL no memory\n");
        return;
    }
    /* Written beside the target, so a failed upload leaves the old file alone. */
    char tmp[176];
    snprintf(tmp, sizeof tmp, "%s.tmp", path);
    FILE *f = fopen(tmp, "wb");
    if (!f) {
        free(chunk);
        REPLY("FILE_WRITE FAIL open\n");
        return;
    }
    copper_log_silence_push();
    REPLY("FILE_WRITE READY\n");
    set_baud(baud);

    const uint32_t wait = packet_wait_ms(baud), linger = 3 * wait;
    size_t got = 0;
    uint32_t c = 0;
    for (;;) {
        uint8_t hdr[8];
        /* Have it all: stay a moment, in case the last answer was lost. */
        int n = uart_read_bytes(UART_NUM_0, hdr, sizeof hdr, pdMS_TO_TICKS(got >= len ? linger : 5000));
        if (n <= 0) break;
        uint32_t off, pkt_crc;
        memcpy(&off, hdr, 4);
        memcpy(&pkt_crc, hdr + 4, 4);
        bool good = n == sizeof hdr && off <= got && off < len;
        if (good) {
            size_t want = len - off < FILE_PACKET ? len - off : FILE_PACKET;
            good = uart_read_bytes(UART_NUM_0, chunk, want, pdMS_TO_TICKS(wait)) == (int)want &&
                   esp_rom_crc32_le(esp_rom_crc32_le(0, hdr, 4), chunk, want) == pkt_crc;
            if (good && off == got) {         /* otherwise a repeat: answer it, write nothing */
                fwrite(chunk, 1, want, f);
                c = esp_rom_crc32_le(c, chunk, want);
                got += want;
            }
        }
        if (!good) drain_input(chunk);
        uint32_t next = got, inv = ~next;
        uint8_t ans[9] = { 'A' };
        memcpy(ans + 1, &next, 4);
        memcpy(ans + 5, &inv, 4);
        uart_write_bytes(UART_NUM_0, ans, sizeof ans);
    }
    bool closed = fclose(f) == 0;

    /* The bytes arrived; now see that the card has them. */
    bool on_card = false;
    if (closed && got == len && c == crc && (f = fopen(tmp, "rb"))) {
        uint32_t cc = 0;
        size_t total = 0, r;
        while ((r = fread(chunk, 1, FILE_PACKET, f)) > 0) {
            cc = esp_rom_crc32_le(cc, chunk, r);
            total += r;
        }
        fclose(f);
        on_card = total == len && cc == crc;
    }
    free(chunk);

    restore_console();
    copper_log_silence_pop();

    if (got != len || c != crc) {
        unlink(tmp);
        REPLY("FILE_WRITE FAIL transfer: %u of %u bytes, crc %08" PRIX32 " (want %08" PRIX32 ")\n",
              (unsigned)got, len, c, crc);
    } else if (!on_card) {
        unlink(tmp);
        REPLY("FILE_WRITE FAIL the card does not read back the same\n");
    } else if (a2_disk_path_mounted(path)) {
        unlink(tmp);
        REPLY("FILE_WRITE FAIL that disk was mounted during upload: eject it first\n");
    } else {
        /* Keep the old file until the new one is in place: unlinking first meant
         * a failed rename lost both copies. */
        char bak[180];
        snprintf(bak, sizeof bak, "%s.bak", path);
        unlink(bak);
        const bool had_old = rename(path, bak) == 0;
        if (rename(tmp, path) != 0) {
            if (had_old) rename(bak, path);
            unlink(tmp);
            REPLY("FILE_WRITE FAIL rename\n");
        } else {
            if (had_old) unlink(bak);
            REPLY("FILE_WRITE OK\n");
        }
    }
}


/* ---- The Web UI's debugger (Ctrl+B), strings as protocol.js and stream.js expect ----
 * The RTL debug FSM (src/debug_ctrl.v) can halt the CPU, read its registers and
 * peek/poke U11 through the DBG_* commands, but this text debugger still runs the
 * machine and reads RAM through the VRAM capture.  Wiring the DBG_* API into this
 * console is the debugger milestone's job; until then `mem` follows the capture
 * rules below. */
static TaskHandle_t s_live_task;

/* A command's reply goes back the way the command came. */
static void say(const void *s, size_t len)
{
    if (xTaskGetCurrentTaskHandle() == s_live_task) a2_live_reply(s, len);
    else uart_write_bytes(UART_NUM_0, s, len);
}

static void dbg_say(const char *s)
{
    say(s, strlen(s));
}

static void dbg_hex(const uint8_t *p, size_t len)
{
    char row[132];
    for (size_t i = 0; i < len; i += 64) {
        char *o = row;
        for (size_t j = i; j < i + 64 && j < len; j++) o += sprintf(o, "%02X", p[j]);
        strcpy(o, "\r\n");
        dbg_say(row);
    }
}

static StaticSemaphore_t s_dbg_mux_buf;
static SemaphoreHandle_t s_dbg_mux;

static void dbg_lock(void)
{
    if (!s_dbg_mux) {
        static portMUX_TYPE mux_init = portMUX_INITIALIZER_UNLOCKED;
        portENTER_CRITICAL(&mux_init);
        if (!s_dbg_mux) s_dbg_mux = xSemaphoreCreateRecursiveMutexStatic(&s_dbg_mux_buf);
        portEXIT_CRITICAL(&mux_init);
    }
    if (s_dbg_mux) xSemaphoreTakeRecursive(s_dbg_mux, portMAX_DELAY);
}

static void dbg_unlock(void)
{
    if (s_dbg_mux) xSemaphoreGiveRecursive(s_dbg_mux);
}

#ifdef Q2E_DEBUGGER
static bool s_dbg_halted;   /* the DBG_PEEK/POKE path is only valid while halted */

static void dbg_show_mem(uint16_t addr, const uint8_t *b, int n)
{
    char row[96];
    char *o = row + sprintf(row, "$%04X: ", addr);
    for (int i = 0; i < n; i++) o += sprintf(o, i == 7 ? "%02X  " : "%02X ", b[i]);
    *o++ = '|';
    for (int i = 0; i < n; i++) {
        const uint8_t c = b[i] & 0x7F;
        *o++ = (c >= 0x20 && c <= 0x7E) ? (char)c : '.';
    }
    strcpy(o, "|\r\n");
    dbg_say(row);
}

static void dbg_mem(uint16_t addr)
{
    uint8_t b[16];
    /* A halted machine can be peeked through U11, which the live capture
     * cannot reach; a running one still uses the display-window capture. */
    if (s_dbg_halted) {
        uint8_t got = 0;
        if (a2_dbg_peek(addr, Q2E_DBG_BANK_MAIN, 16, b, &got) == ESP_OK) {
            dbg_show_mem(addr, b, got);
            return;
        }
    }
    if (a2_read_vram(addr, b, sizeof b) == ESP_OK) {
        dbg_show_mem(addr, b, sizeof b);
        return;
    }
    dbg_say("RAM read failed (U11 needs a halted DBG_PEEK)\r\n");
}

static uint16_t dbg_pc(void)
{
    uint16_t pc = 0;
    a2_dbg_status(NULL, &pc);
    return pc;
}

static void dbg_regs(void)
{
    uint16_t pc = 0;
    uint8_t r[8], base = 0;
    char row[128];

    if (!s_dbg_halted && !a2_dbg_halted() && a2_dbg_halt() != ESP_OK) {
        dbg_say("dbg regs: halt failed\r\n");
        return;
    }
    s_dbg_halted = true;
    esp_err_t e = a2_dbg_regs(&pc, r, &base);
    if (e == ESP_ERR_NOT_SUPPORTED) {
        snprintf(row, sizeof row,
                 "PC:$%04X (registers need a breakpoint catch; a plain halt has only PC)\r\n",
                 dbg_pc());
        dbg_say(row);
        return;
    }
    if (e != ESP_OK) {
        dbg_say("dbg regs: no reply\r\n");
        return;
    }
    /* image = {PCH, PCL, P, P, A, X, Y, SP} (debug_ctrl.v regs_flat) */
    const uint8_t P = r[2];
    char fl[9];
    fl[0] = (P & 0x80) ? 'N' : '-';
    fl[1] = (P & 0x40) ? 'V' : '-';
    fl[2] = '-';
    fl[3] = (P & 0x10) ? 'B' : '-';
    fl[4] = (P & 0x08) ? 'D' : '-';
    fl[5] = (P & 0x04) ? 'I' : '-';
    fl[6] = (P & 0x02) ? 'Z' : '-';
    fl[7] = (P & 0x01) ? 'C' : '-';
    fl[8] = 0;
    uint8_t op = 0, got = 0;
    a2_dbg_peek(pc, Q2E_DBG_BANK_MAIN, 1, &op, &got);
    snprintf(row, sizeof row,
             "PC:$%04X A:$%02X X:$%02X Y:$%02X SP:$%02X P:[%s] OP:$%02X\r\n",
             pc, r[4], r[5], r[6], r[7], fl, op);
    dbg_say(row);
    (void)base;
}

static void dbg_line(char *args)
{
    while (*args == ' ') args++;
    char row[128];

    if (!*args || !strcmp(args, "help")) {
        dbg_say("dbg: halt|cont|step [cycle]|regs|status|bp set <slot> <addr> [x|r|w]|bp clr [slot]|peek <addr> [bank] [len]|poke <addr> <bank> <bytes>\r\n");
        return;
    }
    if (!strcmp(args, "halt")) {
        esp_err_t e = a2_dbg_halt();
        if (e != ESP_OK) { snprintf(row, sizeof row, "dbg halt: %d\r\n", e); dbg_say(row); return; }
        s_dbg_halted = true;
        snprintf(row, sizeof row, "PC:$%04X\r\n", dbg_pc());
        dbg_say(row);
        return;
    }
    if (!strcmp(args, "cont")) {
        esp_err_t e = a2_dbg_cont();
        s_dbg_halted = false;
        dbg_say(e == ESP_OK ? "Running\r\n" : "dbg cont: failed\r\n");
        return;
    }
    if (!strncmp(args, "step", 4)) {
        const bool cycle = strstr(args, "cycle") != NULL || strstr(args, " 1") != NULL;
        if (!s_dbg_halted && a2_dbg_halt() != ESP_OK) {
            dbg_say("dbg step: halt failed\r\n");
            return;
        }
        s_dbg_halted = true;
        esp_err_t e = a2_dbg_step(cycle);
        if (e != ESP_OK) { dbg_say("dbg step: failed\r\n"); return; }
        s_dbg_halted = true;
        snprintf(row, sizeof row, "PC:$%04X\r\n", dbg_pc());
        dbg_say(row);
        return;
    }
    if (!strncmp(args, "regs", 4)) {
        dbg_regs();
        return;
    }
    if (!strncmp(args, "status", 6)) {
        uint8_t st = 0;
        uint16_t pc = 0;
        a2_dbg_status(&st, &pc);
        snprintf(row, sizeof row, "DBG:$%02X PC:$%04X%s%s%s%s\r\n", st, pc,
                 (st & Q2E_TEL_DBG_ST_HALTED) ? " halted" : "",
                 (st & Q2E_TEL_DBG_ST_PARKED) ? " parked" : "",
                 (st & Q2E_TEL_DBG_ST_TRAMP)  ? " tramp" : "",
                 (st & Q2E_TEL_DBG_ST_BP_HIT) ? " bp" : "");
        dbg_say(row);
        return;
    }
    if (!strncmp(args, "peek ", 5)) {
        unsigned a = 0, bank = 0, len = 16;
        if (sscanf(args + 5, "%x %u %u", &a, &bank, &len) < 1) {
            dbg_say("dbg peek <addr> [bank] [len]\r\n");
            return;
        }
        if (len == 0 || len > 16) len = 16;
        if (!s_dbg_halted && a2_dbg_halt() != ESP_OK) {
            dbg_say("dbg peek: halt failed\r\n");
            return;
        }
        s_dbg_halted = true;
        uint8_t b[16], got = 0;
        esp_err_t e = a2_dbg_peek((uint16_t)a, (uint8_t)bank, (uint8_t)len, b, &got);
        if (e == ESP_OK) dbg_show_mem((uint16_t)a, b, got);
        else             dbg_say("dbg peek: no reply\r\n");
        return;
    }
    if (!strncmp(args, "poke ", 5)) {
        char *p = args + 5;
        unsigned a = strtoul(p, &p, 16);
        unsigned bank = strtoul(p, &p, 10);
        uint8_t d[8];
        int len = 0;
        while (*p && len < 8) {
            while (*p == ' ') p++;
            if (!isxdigit((unsigned char)*p)) break;
            d[len++] = (uint8_t)strtoul(p, &p, 16);
        }
        if (len == 0) { dbg_say("dbg poke <addr> <bank> <bytes>\r\n"); return; }
        if (!s_dbg_halted && a2_dbg_halt() != ESP_OK) {
            dbg_say("dbg poke: halt failed\r\n");
            return;
        }
        s_dbg_halted = true;
        esp_err_t e = a2_dbg_poke((uint16_t)a, (uint8_t)bank, (uint8_t)len, d);
        dbg_say(e == ESP_OK ? "OK\r\n" : "dbg poke: no reply\r\n");
        return;
    }
    if (!strncmp(args, "bp ", 3) || !strcmp(args, "bp")) {
        const char *sub = args + 2;
        while (*sub == ' ') sub++;
        if (!strncmp(sub, "set ", 4)) {
            unsigned slot = 0, addr = 0;
            char mode[8] = "x";
            int n = sscanf(sub + 4, "%u %x %7s", &slot, &addr, mode);
            if (n < 2 || slot > 3) {
                dbg_say("dbg bp set <slot 0-3> <hexaddr> [x|r|w]\r\n");
                return;
            }
            bool sync_only = (mode[0] == 'x' || mode[0] == 'X');
            bool rwb = (mode[0] == 'r' || mode[0] == 'R' || sync_only);
            esp_err_t e = a2_dbg_bp_set((uint8_t)slot, (uint16_t)addr, sync_only, rwb);
            if (e == ESP_OK) {
                snprintf(row, sizeof row, "BP%u:$%04X (%c)\r\n", slot, addr & 0xFFFF, sync_only ? 'x' : (rwb ? 'r' : 'w'));
                dbg_say(row);
            } else {
                snprintf(row, sizeof row, "dbg bp set: %d\r\n", e);
                dbg_say(row);
            }
            return;
        }
        if (!strncmp(sub, "clr", 3)) {
            unsigned slot = 0xFF;
            if (sub[3] == ' ') sscanf(sub + 4, "%u", &slot);
            esp_err_t e = a2_dbg_bp_clr((uint8_t)slot);
            dbg_say(e == ESP_OK ? "BP cleared\r\n" : "dbg bp clr: failed\r\n");
            return;
        }
        dbg_say("dbg bp set <slot 0-3> <hexaddr> [x|r|w] | dbg bp clr [slot]\r\n");
        return;
    }
    dbg_say("dbg: halt|cont|step|regs|status|bp|peek|poke\r\n");
}


#endif /* Q2E_DEBUGGER: no halt/step/regs/peek/poke console path in the release image */

/* $SS <flags>, the text page, then the encoded image: $IM PNG|BMP, its bytes as hex, $SEND
 * (stream.js).  The engine's USB destination. */
static void dbg_screen(void)
{
    a2_screencap_t cap;
    if (a2_screencap_take(&cap) != ESP_OK) {
        dbg_say("Screen read failed\r\n");
        return;
    }
    const uint8_t vm = cap.video_mode;
    const bool page2 = (vm & Q2E_TEL_VID_PAGE2) && !(vm & Q2E_TEL_VID_80STORE);
    const uint8_t flags = ((vm & Q2E_TEL_VID_TEXT) ? 0x01 : 0) | (page2 ? 0x02 : 0) |
                          ((vm & Q2E_TEL_VID_MIXED) ? 0x04 : 0) | ((vm & Q2E_TEL_VID_HIRES) ? 0x08 : 0) |
                          (cap.ddr_ready ? 0x10 : 0) | ((vm & Q2E_TEL_VID_DHIRES) ? 0x20 : 0) |
                          ((vm & Q2E_TEL_VID_COL80) ? 0x40 : 0) | (cap.partial ? 0x80 : 0);
    char head[16];
    sprintf(head, "$SS %02X\r\n", flags);
    copper_log_silence_push(); /* a log line in here would corrupt the frame */
    dbg_say(head);
    dbg_hex(cap.text, 1024);
    dbg_say(cap.png ? "$IM PNG\r\n" : "$IM BMP\r\n");
    dbg_hex(cap.data, cap.len);
    dbg_say("$SEND\r\n");
    uart_wait_tx_done(UART_NUM_0, pdMS_TO_TICKS(3000));
    copper_log_silence_pop();
    a2_screencap_free(&cap);
}

/* The USB side of a2_api.c: "api <id> <METHOD> <path>[?query] [body]"; api.js has the frame. */
static void api_line(char *args)
{
    char *save = NULL;
    const char *id = strtok_r(args, " ", &save);
    const char *method = strtok_r(NULL, " ", &save);
    char *path = strtok_r(NULL, " ", &save);
    if (!id || !method || !path) return;

    a2_api_req_t in = { .query = NULL, .body = (save && *save) ? save : NULL };
    char *q = strchr(path, '?');
    if (q) {
        *q = '\0';
        in.query = q + 1;
    }

    static a2_api_resp_t r; /* this task only */
    memset(&r, 0, sizeof(r));
    a2_api_call(method, path, &in, &r);

    char row[192];
    copper_log_silence_push(); /* a log line in here would corrupt the frame */
    snprintf(row, sizeof row, "$API %s %d %s %u %08" PRIX32 "\r\n", id, r.status, r.type, (unsigned)r.len,
             (uint32_t)mz_crc32(0, r.data, r.len));
    dbg_say(row);
    for (int i = 0; i < 2; i++) {
        if (!r.hdr[i][0]) continue;
        snprintf(row, sizeof row, "$APH %s: %s\r\n", r.hdr[i][0], r.hdr[i][1]);
        dbg_say(row);
    }
    dbg_hex(r.data, r.len);
    snprintf(row, sizeof row, "$APE %s\r\n", id);
    dbg_say(row);
    uart_wait_tx_done(UART_NUM_0, pdMS_TO_TICKS(3000));
    copper_log_silence_pop();
    a2_api_free(&r);
}

#ifdef Q2E_DEBUGGER
/* A debugger key.  False: not a debugger key, so the sender isn't talking to the debugger. */
static bool dbg_key(uint8_t ch, bool *dbg)
{
    static uint16_t addr = 0x0400;
    switch (ch) {
    case '?': case 'h':
        dbg_say("\r\nCmds: r=Regs c=Cont s=Step H=Halt m=Mem t=Stat w=Scr x=Rst v=Ver h=Help\r\n");
        break;
    case 'r':
        dbg_line("regs");
        break;
    case 's':
        dbg_line("step");
        break;
    case 'H':
        dbg_line("halt");
        break;
    case 'c':
        *dbg = false;
        dbg_line("cont");
        dbg_say("\r\n[Resuming...]\r\n");
        return true;
    case '0': addr = 0x0000; dbg_mem(addr); addr += 16; break;
    case '1': addr = 0x0100; dbg_mem(addr); addr += 16; break;
    case '4': addr = 0x0400; dbg_mem(addr); addr += 16; break;
    case '8': addr = 0x0800; dbg_mem(addr); addr += 16; break;
    case 'f': addr = 0xFA60; dbg_mem(addr); addr += 16; break;
    case 'm': dbg_mem(addr); addr += 16; break;
    case 't': {
        char row[40];
        a2_status_line(row, sizeof row);
        dbg_say(row);
        break;
    }
    case 'v':
        dbg_say("FW:" FW_VERSION "\r\n");
        break;
    case 'w': dbg_screen(); break;
    case 'x':
        a2_reset_warm();
        break;
    default:
        return false;
    }
    dbg_say("\r\n> ");
    return true;
}
#endif /* Q2E_DEBUGGER */

/* The console, once per link.  Only the raw transfers and $API frames are USB's alone. */
static int link_read(bool live, void *buf, size_t len, TickType_t wait)
{
    return live ? (int)a2_live_read(buf, len, wait) : uart_read_bytes(UART_NUM_0, buf, len, wait);
}

/* The console's drive names: s<1-7>d<1-2> (e.g. s6d1, s6d2, s7d1, s7d2). */
static bool drive_named(const char *name, int *slot, int *drive)
{
    *slot = Q2E_SLOT_DISK2 ? Q2E_SLOT_DISK2 : 6;
    *drive = 1;
    if (!name) return false;
    if ((name[0] == 's' || name[0] == 'S') &&
        (name[1] >= '1' && name[1] <= '7') &&
        (name[2] == 'd' || name[2] == 'D') &&
        (name[3] == '1' || name[3] == '2') &&
        name[4] == '\0') {
        *slot = name[1] - '0';
        *drive = name[3] - '0';
        return true;
    }
    return false;
}

static void task(void *arg)
{
    const bool live = arg != NULL;
    char line[512];
    size_t n = 0;
#ifdef Q2E_DEBUGGER
    bool dbg = false;
#endif
    bool in_line = false; /* a Ctrl+U command line, which the debugger must not take key by key */
    (void)in_line;        /* only the Q2E_DEBUGGER key path reads it back */
    /* Legacy FF <sub> packets from older clients (06/07 SSC bridge, now on SPI 0x60-0x62):
     * skip their payload bytes so they never spill into the console line buffer. */
    static const uint8_t ff_payload[] = { 0, 0, 0, 0, 0, 0, 2, 1 };
    for (;;) {
        uint8_t ch;
        if (link_read(live, &ch, 1, portMAX_DELAY) != 1) continue;

        // Native TP20K Web Serial / WebSocket input protocol packets:
        if (ch == Q2E_PKT_LEADER_KEY) { // Key packet: [0xFE, code, buttons]
            uint8_t payload[2];
            if (link_read(live, payload, 2, pdMS_TO_TICKS(100)) == 2) {
                a2_send_key_from(A2_INPUT_SRC_WEB, payload[0], payload[1]);
            }
            continue;
        }
        if (ch == Q2E_PKT_LEADER_SPECIAL) { // Gamepad / Control packet: [0xFF, sub, ...]
            uint8_t sub;
            if (link_read(live, &sub, 1, pdMS_TO_TICKS(100)) == 1) {
                if (sub == Q2E_PKT_SPECIAL_KEYS_UP) { // All keys up
                    a2_send_keys_up();
                } else if (sub == Q2E_PKT_SPECIAL_RESET) { // Reset: [0xFF, 0x03, buttons]
                    uint8_t btn;
                    if (link_read(live, &btn, 1, pdMS_TO_TICKS(100)) == 1) {
                        a2_send_reset_from(A2_INPUT_SRC_WEB, (btn & Q2E_PKT_RESET_HELD) != 0,
                                           btn & Q2E_PKT_BTN_MASK);
                    }
                } else if (sub == Q2E_PKT_SPECIAL_GAMEPAD) { // [0xFF, 0x01, buttons, pdl0, pdl1]
                    uint8_t pad[3];
                    if (link_read(live, pad, 3, pdMS_TO_TICKS(100)) == 3) {
                        a2_send_gamepad_from(A2_INPUT_SRC_WEB, pad[0], pad[1], pad[2]);
                    }
                } else if (sub == Q2E_PKT_SPECIAL_MOUSE) { // [0xFF, 0x05, buttons, dx, dy]
                    uint8_t m[3];
                    if (link_read(live, m, 3, pdMS_TO_TICKS(100)) == 3) {
                        a2_send_mouse_from(A2_INPUT_SRC_WEB, m[0], (int8_t)m[1], (int8_t)m[2]);
                    }
                } else if (sub < sizeof ff_payload) {
                    // Drop it, or it lands in the command line.
                    uint8_t skip[13];
                    link_read(live, skip, ff_payload[sub], pdMS_TO_TICKS(100));
                }
            }
            continue;
        }
        if (ch == 0x02) { // CTRL_B toggles the debugger
#ifdef Q2E_DEBUGGER
            dbg = !dbg;
            dbg_say(dbg ? "\r\n[ Apple //e Debugger ] (h=Help, c=Cont, H=Halt)\r\n> " : "\r\n[Resuming...]\r\n");
#else
            /* No debugger in this image.  Swallowed rather than passed on, so a
             * stray Ctrl+B cannot prefix a console command with a raw 0x02. */
#endif
            continue;
        }
        if (ch == 0x15) { // CTRL_U: kill the line, so stray debugger keys can't prefix a command
            n = 0;
            in_line = true;
            continue;
        }

        if (ch != '\n' && ch != '\r') {
#ifdef Q2E_DEBUGGER
            if (dbg && !in_line) {
                dbg_lock();
                const bool handled = dbg_key(ch, &dbg);
                dbg_unlock();
                if (handled) continue;
                dbg = false; // e.g. fpga_sram_load.py, on a port a closed page left in the debugger
            }
#endif
            if (n < sizeof line - 1) line[n++] = (char)ch;
            continue;
        }
        in_line = false;
        line[n] = 0;
        n = 0;
        if (line[0] == '\0') continue;
        if (live && (!strncmp(line, "FILE_", 5) || !strncmp(line, "FPGA_", 5) || !strncmp(line, "api ", 4) ||
                     !strncmp(line, "rm ", 3) || !strncmp(line, "del ", 4))) {
            dbg_say("USB only\r\n");
            continue;
        }

        unsigned len;
        uint32_t crc, sum, baud;
        char kw[12];
        char filepath[160];
        baud = CONSOLE_BAUD;
        const int fw = parse_file_write(line, filepath, sizeof filepath, &len, &crc, &baud);
        const int fr = fw == 0 ? parse_file_read(line, filepath, sizeof filepath, &baud) : 0;
        if (fw < 0) {
            REPLY("FILE_WRITE FAIL bad arguments (FILE_WRITE <path> <len> <crc32-hex> <baud>)\n");
        } else if (fr < 0) {
            REPLY("FILE_READ FAIL bad arguments (FILE_READ <path> [baud])\n");
        } else if (fw > 0) {
            handle_file_write(filepath, len, crc, baud);
        } else if (fr > 0) {
            handle_file_read(filepath, baud);
        } else if (sscanf(line, "%11s %u %" SCNx32 " %" SCNx32 " %" SCNu32, kw, &len, &crc, &sum, &baud) == 5 &&
            (!strcmp(kw, "FPGA_SRAM") || !strcmp(kw, "FPGA_FLASH"))) {
            s_fpga_busy = true;              /* the boot watchdog must not restart Copper */
            handle(kw, len, crc, sum, baud);
            s_fpga_busy = false;
        } else {
            // Forward commands to Apple //e
            if (strncmp(line, "api ", 4) == 0) {
                api_line(line + 4);
            } else if (strncmp(line, "debug", 5) == 0 || strncmp(line, "loglevel", 8) == 0) {
                const char *arg = line + (line[0] == 'd' ? 5 : 8);
                while (*arg == ' ') arg++;
                if (!*arg) {
                    esp_log_level_t cur = copper_get_log_level();
                    ESP_LOGI(TAG, "Current log level: %s (%d)", copper_log_level_to_name(cur), (int)cur);
                    ESP_LOGI(TAG, "Usage: debug <none|error|warn|info|debug|verbose|0..5|on|off>");
                } else {
                    esp_log_level_t lvl;
                    if (copper_apply_log_level(arg)) {
                        lvl = copper_get_log_level();
                        ESP_LOGI(TAG, "Log level set to %s (%d)", copper_log_level_to_name(lvl), (int)lvl);
                    } else {
                        ESP_LOGE(TAG, "Invalid log level '%s'. Use none, error, warn, info, debug, verbose, or 0..5", arg);
                    }
                }
            } else if (strcmp(line, "help") == 0) {
                ESP_LOGI(TAG, "Available console commands:");
                ESP_LOGI(TAG, "  debug [level]          - View or set log level (none, error, warn, info, debug, verbose, on, off)");
                ESP_LOGI(TAG, "  status / mode          - Apple //e machine and video state");
                ESP_LOGI(TAG, "  disks / mount / unmount - Drive management and image mounting");
                ESP_LOGI(TAG, "  boot <preset>          - Boot preset disk image");
                ESP_LOGI(TAG, "  reset / coldreset      - Cold start: clear the warm-start vector, rescans slots");
                ESP_LOGI(TAG, "  ctrlreset              - Warm reset: the running program is resumed");
                ESP_LOGI(TAG, "  wifi / wifi_scan       - Wi-Fi status and network scanning");
                ESP_LOGI(TAG, "  modem [status]         - Super Serial Card / virtual modem state");
                ESP_LOGI(TAG, "  modem dial <host[:port]> | modem hangup | modem at <AT...>");
                ESP_LOGI(TAG, "  printer [clear]        - View captured printer output or clear buffer");
                ESP_LOGI(TAG, "  rtc / ntp / ntp_sync   - Real-time clock and network time");
                ESP_LOGI(TAG, "  host [on|off]          - Port 2 USB Host power control");
                ESP_LOGI(TAG, "  capture                - Take Apple //e screen capture to SD");
    ESP_LOGI(TAG, "  frame                  - Hex dump of the last SPI frame from the FPGA");
                ESP_LOGI(TAG, "  speed                  - MicroSD read/write benchmark");
                ESP_LOGI(TAG, "  video [off|color_tv|green|amber|white] - HDMI video mode; no argument: wanted and reported");
                ESP_LOGI(TAG, "  scanl 0|25|50|75       - HDMI scanlines (darken every second line by n%%)");
                ESP_LOGI(TAG, "  turbo [off|3.58|7.16]  - CPU speed; no argument: wanted and reported");
                ESP_LOGI(TAG, "  turbo slow [on|off]    - Drop to 1.023 MHz while the Disk II motor runs");
            } else if (strncmp(line, "type ", 5) == 0) {
                char text[sizeof line + 2];
                snprintf(text, sizeof(text), "%s\r", line + 5);
                ESP_LOGI(TAG, "Console typing: \"%s\"", text);
                a2_type_string(text);
            } else if (strcmp(line, "hello") == 0) {
                ESP_LOGI(TAG, "Console typing: \"Hello World\\r\"");
                a2_type_string("Hello World\r");
            } else if (strcmp(line, "ctrlreset") == 0) {
                ESP_LOGI(TAG, "Sending Apple //e Ctrl-Reset (warm reset)...");
                a2_reset_warm();
            } else if (strcmp(line, "reset") == 0 || strcmp(line, "coldreset") == 0) {
                ESP_LOGI(TAG, "Cold start: holding the CPU, clearing the warm-start vector, releasing...");
                a2_reset_cold();
            } else if (strcmp(line, "auth") == 0 || strncmp(line, "auth ", 5) == 0) {
                const char *arg = line[4] ? line + 5 : "";
                if (!*arg || !strcmp(arg, "status")) {
                    ESP_LOGI(TAG, "Web API token: %s", board_cfg_auth_on() ? "REQUIRED" : "not required");
                    ESP_LOGI(TAG, "Token: %s (%s)", board_cfg_token(),
                             board_cfg_auth_on() ? "send it as X-A2-Token" : "unused while off");
                } else if (!strcmp(arg, "on")) {
                    ESP_LOGI(TAG, "Enforcing the web API token: %s",
                             esp_err_to_name(board_cfg_set_auth(true)));
                } else if (!strcmp(arg, "off")) {
                    /* Console only, on purpose: a network client must never be
                     * able to turn the token off. */
                    if (live) {
                        dbg_say("USB only\r\n");
                    } else {
                        ESP_LOGI(TAG, "Not requiring the web API token: %s",
                                 esp_err_to_name(board_cfg_set_auth(false)));
                    }
                } else if (!strcmp(arg, "rotate")) {
                    ESP_LOGI(TAG, "New token: %s (%s)", board_cfg_token(),
                             esp_err_to_name(board_cfg_rotate_token()));
                } else if (strncmp(arg, "set ", 4) == 0) {
                    ESP_LOGI(TAG, "Setting token: %s", esp_err_to_name(board_cfg_set_token(arg + 4)));
                } else if (strlen(arg) == A2_TOKEN_LEN) {
                    ESP_LOGI(TAG, "Setting token: %s", esp_err_to_name(board_cfg_set_token(arg)));
                } else {
                    ESP_LOGI(TAG, "auth [status|on|off|rotate|set <token>] -- who may use the web API");
                }
            } else if (strcmp(line, "wifi") == 0) {
                char ip_str[32], ssid[33];
                int rssi;
                if (wifi_ntp_link_info(ip_str, ssid, &rssi)) {
                    ESP_LOGI(TAG, "Wi-Fi STA: CONNECTED to \"%s\" (RSSI %d dBm) | IP: %s | Web: http://%s/",
                             ssid[0] ? ssid : "Unknown", rssi, ip_str, ip_str);
                } else {
                    ESP_LOGI(TAG, "Wi-Fi STA: DISCONNECTED");
                }
                const char *ap_pass = wifi_ntp_ap_pass();
                if (ap_pass[0]) {
                    ESP_LOGI(TAG, "Wi-Fi SoftAP: SSID \"%s\" | WPA2 passphrase \"%s\" | Web: http://%s/",
                             COPPER_AP_SSID, ap_pass, COPPER_AP_IP);
                } else {
                    ESP_LOGI(TAG, "Wi-Fi SoftAP: off (it comes up only when the board cannot join a network)");
                }
            } else if (strcmp(line, "modem") == 0 || strncmp(line, "modem ", 6) == 0) {
                const char *arg = line + 5;
                while (*arg == ' ') arg++;
                if (!*arg || strcmp(arg, "status") == 0) {
                    a2_status_t st;
                    a2_get_status(&st);
                    char js[512];
                    ssc_modem_status_json(js, sizeof js);
                    ESP_LOGI(TAG, "SSC: %s | %s", st.ssc_present ? "present" : "absent", js);
                } else if (strncmp(arg, "dial ", 5) == 0) {
                    char cmd[96];
                    snprintf(cmd, sizeof cmd, "ATDT %s", arg + 5);
                    ssc_modem_type(cmd);
                    ESP_LOGI(TAG, "modem: queued \"%s\" (the answer appears on the //e)", cmd);
                } else if (strcmp(arg, "hangup") == 0) {
                    ssc_modem_hangup();
                    ESP_LOGI(TAG, "modem: hangup requested");
                } else if (strncmp(arg, "at ", 3) == 0) {
                    ssc_modem_type(arg + 3);
                    ESP_LOGI(TAG, "modem: queued \"%s\"", arg + 3);
                } else {
                    ESP_LOGI(TAG, "modem [status] | modem dial <host[:port]> | modem hangup | modem at <AT...>");
                }
            } else if (strcmp(line, "printer") == 0 || strncmp(line, "printer ", 8) == 0) {
                const char *arg = line + 7;
                while (*arg == ' ') arg++;
                if (strcmp(arg, "clear") == 0) {
                    printer_clear();
                    ESP_LOGI(TAG, "printer: buffer cleared");
                } else {
                    size_t len = printer_get_len();
                    ESP_LOGI(TAG, "printer: %u bytes captured", (unsigned)len);
                    if (len > 0) {
                        char *buf = heap_caps_malloc(len + 1, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
                        if (!buf) buf = malloc(len + 1);
                        if (buf) {
                            size_t got = printer_copy((uint8_t *)buf, len);
                            buf[got] = '\0';
                            ESP_LOGI(TAG, "--- PRINTER OUTPUT ---\r\n%s\r\n--- END ---", buf);
                            free(buf);
                        }
                    }
                }
            } else if (strncmp(line, "wifi_connect ", 13) == 0) {
                char ssid[33] = "", pass[65] = "";
                if (sscanf(line + 13, "%32s %64s", ssid, pass) >= 1) {
                    ESP_LOGI(TAG, "Configuring Wi-Fi for SSID \"%s\"...", ssid);
                    wifi_set_credentials(ssid, pass[0] ? pass : NULL);
                } else {
                    ESP_LOGE(TAG, "Usage: wifi_connect <ssid> [password]");
                }
            } else if (strcmp(line, "wifi_disconnect") == 0) {
                ESP_LOGI(TAG, "Disconnecting Wi-Fi STA...");
                wifi_ntp_disconnect();   /* same state change as POST /api/wifi/disconnect */
            } else if (strcmp(line, "wifi_scan") == 0) {
                ESP_LOGI(TAG, "Scanning Wi-Fi networks...");
                /* wifi_ntp_scan() is what GET /api/wifi/scan uses: it also copes
                 * with the radio refusing to scan mid-join, which a bare
                 * esp_wifi_scan_start() does not, and it reports how many it found. */
                uint16_t ap_num = 20;
                wifi_ap_record_t *ap_records = calloc(ap_num, sizeof(wifi_ap_record_t));
                if (!ap_records) {
                    ESP_LOGE(TAG, "No memory for the scan");
                } else if (wifi_ntp_scan(ap_records, &ap_num) != ESP_OK) {
                    ESP_LOGE(TAG, "The radio is busy: try again");
                    free(ap_records);
                } else {
                    for (int i = 0; i < ap_num; i++) {
                        if (!ap_records[i].ssid[0]) continue;
                        ESP_LOGI(TAG, "  [%02d] \"%s\" RSSI: %d dBm (auth: %d)",
                                 i + 1, (char *)ap_records[i].ssid, ap_records[i].rssi, ap_records[i].authmode);
                    }
                    free(ap_records);
                }
            
            } else if (strcmp(line, "rtc") == 0) {
                char dt[32] = "";
                float temp_c = 0.0f;
                bool osf = false;
                if (rtc_get_info(dt, sizeof(dt), &temp_c, &osf) == ESP_OK) {
                    ESP_LOGI(TAG, "RTC DS3231MZ: %s | Temp: %.2f C | OSF: %s",
                             dt, temp_c, osf ? "STOPPED (lost power)" : "RUNNING OK");
                } else {
                    ESP_LOGE(TAG, "Failed to read RTC");
                }
            } else if (strncmp(line, "rtc_sync", 8) == 0) {
                int tz = COPPER_RTC_TZ_HOURS;
                if (strlen(line) > 9) sscanf(line + 9, "%d", &tz);
                ESP_LOGI(TAG, "Syncing RTC to system time (UTC%+d)...", tz);
                if (rtc_program_from_system_time(tz) == ESP_OK) {
                    ESP_LOGI(TAG, "RTC synced successfully");
                } else {
                    ESP_LOGE(TAG, "RTC sync failed (system time may not be synced)");
                }
            } else if (strcmp(line, "ntp") == 0) {
                time_t now = time(NULL);
                ESP_LOGI(TAG, "NTP Status: %s | Server: %s | System Epoch: %lld",
                         wifi_ntp_is_synced() ? "SYNCED" : "NOT SYNCED",
                         wifi_ntp_get_server(), (long long)now);
            } else if (strncmp(line, "ntp_sync", 8) == 0) {
                char srv[64] = "";
                if (strlen(line) > 9) sscanf(line + 9, "%63s", srv);
                ESP_LOGI(TAG, "Triggering NTP sync (server: %s)...", srv[0] ? srv : wifi_ntp_get_server());
                if (wifi_ntp_sync_now(srv[0] ? srv : NULL) == ESP_OK) {
                    ESP_LOGI(TAG, "NTP sync succeeded! Time: %lld", (long long)time(NULL));
                    rtc_program_from_system_time(COPPER_RTC_TZ_HOURS);
                } else {
                    ESP_LOGW(TAG, "NTP sync timed out or failed");
                }
            } else if (strcmp(line, "host") == 0) {
                q2e_usb_host_status_t hs = {0};
                q2e_usb_host_get_status(&hs);
                ESP_LOGI(TAG, "USB Host Port 2 (J11): 5V Power %s | Overcurrent Fault: %s | HID=%s (kbd=%u mouse=%u gamepad=%u kbd_rep=%lu kbd_nz=%lu last_kc=0x%02X)",
                         usb_host_power_get() ? "ENABLED (ON)" : "DISABLED (OFF)",
                         usb_host_fault_get() ? "FAULT ACTIVE (OVERCURRENT)" : "NORMAL (OK)",
                         hs.initialized ? "READY" : "OFF",
                         hs.keyboards, hs.mice, hs.gamepads,
                         (unsigned long)hs.kbd_reports,
                         (unsigned long)hs.kbd_nz,
                         hs.kbd_last_kc);
            } else if (strcmp(line, "host on") == 0) {
                usb_host_power_set(true);
                ESP_LOGI(TAG, "USB Host Port 2 (J11) 5V Power set to ON");
            } else if (strcmp(line, "host off") == 0) {
                usb_host_power_set(false);
                ESP_LOGI(TAG, "USB Host Port 2 (J11) 5V Power set to OFF");
            } else if (strcmp(line, "status") == 0) {
#if SELFTEST
                uint32_t st_good = 0, st_total = 0;
                uint8_t st_byte = 0;
                int st_done = 0;
                const bool st_ok = selftest_fpga_status(&st_good, &st_total, &st_byte, &st_done);
                ESP_LOGI(TAG, "FPGA image: %s (firmware %s, good_frames=%" PRIu32 ", total_frames=%" PRIu32 ", status=0x%02X, FPGA_DONE=%d)",
                         st_ok ? "selftest" : "not_selftest",
                         FW_VARIANT, st_good, st_total, st_byte, st_done);
#else
                a2_status_t s = {0};
                a2_get_status(&s);
                const uint8_t vm = s.video_mode;
                ESP_LOGI(TAG, "Apple //e status: CPU=%s kbd_stb=%d akd=%d last_key=0x%02X ddr=%d video_mode=[0x%02X %s Page %d]",
                         s.resb ? "RUNNING" : "RESET",
                         s.kbd_strobe, s.akd, s.last_key, s.ddr_ready,
                         vm, a2_video_mode_name(vm), (vm & Q2E_TEL_VID_PAGE2) ? 2 : 1);
                ESP_LOGI(TAG, "FPGA image: %s (firmware %s)",
                         s.proto_rev ? (s.image_developer ? "q2e_developer" : "q2e")
                                     : "unknown (no pairing fields)",
                         FW_VARIANT);
#endif
            } else if (strcmp(line, "mode") == 0) {
                a2_status_t s = {0};
                a2_get_status(&s);
                uint8_t vm = s.video_mode;
                bool is_text = (vm & Q2E_TEL_VID_TEXT) != 0;
                bool is_mixed = (vm & Q2E_TEL_VID_MIXED) != 0;
                int page = (vm & Q2E_TEL_VID_PAGE2) ? 2 : 1;
                bool is_hires = (vm & Q2E_TEL_VID_HIRES) != 0;
                bool is_80col = (vm & Q2E_TEL_VID_COL80) != 0;
                ESP_LOGI(TAG, "--- Apple //e Video Display State ---");
                ESP_LOGI(TAG, "Raw Softswitch Register: 0x%02X", vm);
                ESP_LOGI(TAG, "Active Mode: %s (%s)", a2_video_mode_name(vm),
                         is_mixed ? "Mixed text/graphics" : "Full screen");
                ESP_LOGI(TAG, "Display Page: Page %d (VRAM base: $%04X)", page,
                         is_text ? (page == 2 ? 0x0800 : 0x0400) : (page == 2 ? 0x4000 : 0x2000));
                ESP_LOGI(TAG, "Character Set: %s", (vm & Q2E_TEL_VID_ALTCHAR) ? "Alternate (MouseText)" : "Primary");
                ESP_LOGI(TAG, "Dimensions: %d%s", a2_video_mode_width(vm),
                         is_hires ? " px" : is_text && is_80col ? " chars" : is_text ? " chars" : " blocks");

            } else if (strcmp(line, "speed") == 0 || strcmp(line, "benchmark") == 0) {
                ESP_LOGI(TAG, "Running SD card benchmark (2 MB read/write)...");
                const size_t TEST_SIZE = 2 * 1024 * 1024;
                const size_t CHUNK = 32 * 1024;
                uint8_t *buf = heap_caps_malloc(CHUNK, MALLOC_CAP_DMA | MALLOC_CAP_INTERNAL);
                if (!buf) buf = malloc(CHUNK);
                if (!buf) {
                    ESP_LOGE(TAG, "Failed to allocate benchmark buffer");
                } else {
                    memset(buf, 0xAA, CHUNK);
                    int64_t t0 = esp_timer_get_time();
                    FILE *f = fopen("/sdcard/speed_test.bin", "wb");
                    if (f) {
                        for (size_t w = 0; w < TEST_SIZE; w += CHUNK) {
                            fwrite(buf, 1, CHUNK, f);
                        }
                        fclose(f);
                        int64_t t_write = esp_timer_get_time() - t0;
                        double wr_speed = (double)TEST_SIZE / ((double)t_write / 1000000.0) / (1024.0 * 1024.0);

                        t0 = esp_timer_get_time();
                        f = fopen("/sdcard/speed_test.bin", "rb");
                        if (f) {
                            size_t total_read = 0;
                            while (total_read < TEST_SIZE) {
                                size_t r = fread(buf, 1, CHUNK, f);
                                if (r <= 0) break;
                                total_read += r;
                            }
                            fclose(f);
                            int64_t t_read = esp_timer_get_time() - t0;
                            double rd_speed = (double)TEST_SIZE / ((double)t_read / 1000000.0) / (1024.0 * 1024.0);
                            ESP_LOGI(TAG, "SD Benchmark: Write = %.2f MB/s (%" PRId64 " ms), Read = %.2f MB/s (%" PRId64 " ms)",
                                     wr_speed, t_write / 1000, rd_speed, t_read / 1000);
                        }
                        unlink("/sdcard/speed_test.bin");
                    } else {
                        ESP_LOGE(TAG, "Failed to create /sdcard/speed_test.bin");
                    }
                    free(buf);
                }
            } else if (strncmp(line, "rm ", 3) == 0 || strncmp(line, "del ", 4) == 0) {
                const char *fname = line + (line[0] == 'r' ? 3 : 4);
                while (*fname == ' ') fname++;
                char fpath[320];
                if (fname[0] == '/') {
                    /* strncpy without a terminator read past this buffer into the
                     * log and into unlink(); snprintf always terminates. */
                    snprintf(fpath, sizeof(fpath), "%s", fname);
                } else {
                    snprintf(fpath, sizeof(fpath), A2_DISKS_DIR "/%s", fname);
                }
                if (a2_disk_path_mounted(fpath)) {
                    ESP_LOGE(TAG, "Delete %s: FAILED, that disk is in a drive: eject it first", fpath);
                } else {
                    int res = unlink(fpath);
                    ESP_LOGI(TAG, "Delete %s: %s", fpath, res == 0 ? "OK" : "FAILED");
                }
            } else if (strcmp(line, "disks") == 0) {
                a2_disk_status_t ds = {0};
                a2_disk_get_status(&ds);
                ESP_LOGI(TAG, "--- Apple //e Mounted Drives ---");
                for (int i = 0; i < 4; i++) {
                    if (i < 2)
                        ESP_LOGI(TAG, "Slot 6 Drive %d (Floppy): %s (%u KB)", i + 1,
                                 ds.mounted[i] ? ds.path[i] : "(empty)", (unsigned)(ds.bytes[i] / 1024));
                    else
                        ESP_LOGI(TAG, "Slot 7 Drive %d (ProDOS HD): %s (%u blocks, %u KB)", i - 1,
                                 ds.mounted[i] ? ds.path[i] : "(empty)", (unsigned)ds.blocks[i - 2],
                                 (unsigned)(ds.blocks[i - 2] / 2));
                }
                if (ds.save_failed) ESP_LOGE(TAG, "Floppy save failing, retrying: S6D1 %s, S6D2 %s", ds.save_failed & 1 ? "YES" : "no", ds.save_failed & 2 ? "YES" : "no");
                ESP_LOGI(TAG, "Floppy Head: QTR=%u (Trk %.2f) | DskDiag: rd_ok=%d pres=%d drv=%d mot=%d tv=%d lk_ok=%d ok0=%d busy=%d tidx=%u",
                         ds.dsk_head, (float)ds.dsk_head / 4.0f,
                         (ds.dbg_flags >> 7) & 1, (ds.dbg_flags >> 6) & 1, (ds.dbg_flags >> 5) & 1, (ds.dbg_flags >> 4) & 1,
                         (ds.dbg_flags >> 3) & 1, (ds.dbg_flags >> 2) & 1, (ds.dbg_flags >> 1) & 1, ds.dbg_flags & 1,
                         ds.dbg_tidx);
                ESP_LOGI(TAG, "--- Available Disks in " A2_DISKS_DIR "/ ---");
                DIR *d = opendir(A2_DISKS_DIR);
                if (d) {
                    struct dirent *de;
                    while ((de = readdir(d))) {
                        if (de->d_name[0] != '.') {
                            ESP_LOGI(TAG, "  %s", de->d_name);
                        }
                    }
                    closedir(d);
                } else {
                    ESP_LOGW(TAG, "Could not open " A2_DISKS_DIR "/");
                }
            } else if (strncmp(line, "boot ", 5) == 0) {
                const char *preset = line + 5;
                esp_err_t err = a2_disk_boot_preset(preset);
                ESP_LOGI(TAG, "Boot preset '%s': %s", preset, err == ESP_OK ? "OK" : "FAILED");
            } else if (strncmp(line, "mount ", 6) == 0) {
                char drv_name[16] = "", fname[128] = "";
                if (sscanf(line + 6, "%15s %127[^\n]", drv_name, fname) == 2) {
                    if (live && !a2_api_disk_name_ok(fname)) {
                        dbg_say("USB only: mount path must be a disk filename\r\n");
                        continue;
                    }
                    char fullpath[160];
                    if (fname[0] == '/') {
                        snprintf(fullpath, sizeof(fullpath), "%s", fname);
                    } else {
                        snprintf(fullpath, sizeof(fullpath), A2_DISKS_DIR "/%s", fname);
                    }
                    int slot, drive;
                    if (!drive_named(drv_name, &slot, &drive)) {
                        ESP_LOGE(TAG, "Usage: mount <s6d1|s6d2|s7d1|s7d2> <filename>");
                    } else {
                        esp_err_t err = a2_disk_mount(slot, drive, fullpath);
                        ESP_LOGI(TAG, "Mount %s %s: %s", drv_name, fullpath, err == ESP_OK ? "OK" : "FAILED");
                    }
                } else {
                    ESP_LOGE(TAG, "Usage: mount <s6d1|s6d2|s7d1|s7d2> <filename>");
                }
            } else if (strncmp(line, "unmount ", 8) == 0) {
                char drv_name[16] = "";
                int slot, drive;
                if (sscanf(line + 8, "%15s", drv_name) == 1 && drive_named(drv_name, &slot, &drive)) {
                    esp_err_t err = a2_disk_unmount(slot, drive);
                    ESP_LOGI(TAG, "Unmount %s: %s", drv_name, err == ESP_OK ? "OK" : "FAILED");
                } else {
                    ESP_LOGE(TAG, "Usage: unmount <s6d1|s6d2|s7d1|s7d2>");
                }
            } else if (strcmp(line, "video") == 0 || strncmp(line, "video ", 6) == 0 ||
                       strncmp(line, "scanl ", 6) == 0) {
                uint8_t want = a2_video_wanted(), field;
                bool good = true;
                if (line[0] == 's') {
                    char *end;
                    const long pct = strtol(line + 6, &end, 10);
                    good = end != line + 6 && *end == '\0' && q2e_scanl_parse((int)pct, &field);
                    if (good) want = Q2E_VCFG(Q2E_VCFG_VMODE(want), field);
                } else if (line[5] == ' ') {
                    good = q2e_vmode_parse(line + 6, &field);
                    if (good) want = Q2E_VCFG(field, Q2E_VCFG_SCANL(want));
                }
                if (!good) {
                    ESP_LOGE(TAG, "Usage: video [off|color_tv|green|amber|white] / scanl 0|25|50|75");
                } else {
                    if (board_cfg_set_vcfg(want) != ESP_OK) {
                        ESP_LOGE(TAG, "Could not save the video setting");
                    }
                    a2_status_t st;
                    a2_get_status(&st);
                    char rep[32];
                    if (!st.tel_valid)         snprintf(rep, sizeof rep, "unknown");
                    else if (!st.vcfg_present) snprintf(rep, sizeof rep, "absent");
                    else snprintf(rep, sizeof rep, "%s %d%%", q2e_vmode_name(Q2E_VCFG_VMODE(st.vcfg_echo)),
                                  q2e_scanl_percent(Q2E_VCFG_SCANL(st.vcfg_echo)));
                    ESP_LOGI(TAG, "Video: wanted %s %d%%, reported %s", q2e_vmode_name(Q2E_VCFG_VMODE(want)),
                             q2e_scanl_percent(Q2E_VCFG_SCANL(want)), rep);
                }
            } else if (strcmp(line, "turbo") == 0 || strncmp(line, "turbo ", 6) == 0) {
                uint8_t want = a2_speed_wanted();
                bool set = false, ok = true;
                const char *arg = (line[5] == ' ') ? line + 6 : NULL;
                if (arg && strncmp(arg, "slow", 4) == 0 && (arg[4] == '\0' || arg[4] == ' ')) {
                    const char *v = arg + 4;
                    while (*v == ' ') v++;
                    if (*v == '\0') {
                        ESP_LOGI(TAG, "Disk auto-slow is %s", (want & Q2E_SPD_SLOW_DISK) ? "on" : "off");
                    } else if (!strcmp(v, "on") || !strcmp(v, "1")) {
                        want |= Q2E_SPD_SLOW_DISK;
                        set = true;
                    } else if (!strcmp(v, "off") || !strcmp(v, "0")) {
                        want &= (uint8_t)~Q2E_SPD_SLOW_DISK;
                        set = true;
                    } else {
                        ok = false;
                    }
                } else if (arg) {
                    uint8_t rate;
                    if (board_cfg_spd_parse(arg, &rate)) {
                        want = (uint8_t)((want & Q2E_SPD_SLOW_DISK) | rate);
                        set = true;
                    } else {
                        ok = false;
                    }
                }
                if (!ok) {
                    ESP_LOGE(TAG, "Usage: turbo [off|1|3.58|7.16] / turbo slow [on|off]");
                } else {
                    if (set && board_cfg_set_spd(want) != ESP_OK) {
                        ESP_LOGE(TAG, "Could not save the CPU speed");
                    }
                    a2_status_t st;
                    a2_get_status(&st);
                    char rep[64];
                    if (!st.tel_valid)        snprintf(rep, sizeof rep, "unknown");
                    else if (!st.spd_present) snprintf(rep, sizeof rep, "absent (this image has no 0x49 register)");
                    else snprintf(rep, sizeof rep, "%s%s", board_cfg_spd_name(st.spd_echo & Q2E_SPD_MASK),
                                  (st.spd_echo & Q2E_SPD_SLOW_DISK) ? ", slow for the drive" : "");
                    ESP_LOGI(TAG, "CPU: wanted %s%s, reported %s",
                             board_cfg_spd_name(want & Q2E_SPD_MASK),
                             (want & Q2E_SPD_SLOW_DISK) ? ", slow for the drive" : "", rep);
                }
            } else if (strcmp(line, "ram") == 0 || strncmp(line, "ram ", 4) == 0) {
                const char *arg = (line[3] == ' ') ? line + 4 : NULL;
                while (arg && *arg == ' ') arg++;
                if (arg && *arg == '\0') arg = NULL;
                if (!arg) {
                    ESP_LOGI(TAG, "RamWorks III: %s", board_cfg_ram_name(board_cfg_ram()));
                } else {
                    uint8_t code = 0;
                    if (!board_cfg_ram_parse(arg, &code)) {
                        ESP_LOGE(TAG, "Usage: ram [64kb|256kb|512kb|1mb|4mb|8mb|16mb]");
                    } else if (board_cfg_set_ram(code) != ESP_OK) {
                        ESP_LOGE(TAG, "Could not save the RamWorks size");
                    } else {
                        ESP_LOGI(TAG, "RamWorks III: %s (applied & saved)", board_cfg_ram_name(code));
                    }
                }
            } else if (strcmp(line, "splash 0") == 0 || strcmp(line, "splash 1") == 0) {
                a2_disk_set_splash(line[7] == '1');
                ESP_LOGI(TAG, "Splash %s on the next boot", line[7] == '1' ? "on" : "off");
            } else if (strcmp(line, "config reset") == 0 || strcmp(line, "config reset all") == 0) {
                const bool all = strcmp(line, "config reset all") == 0;
                if (board_cfg_reset_to_profile() == ESP_OK) {
                    if (all) a2_disk_reset_drives_to_profile();
                    ESP_LOGI(TAG, "Reset %s to profile '%s' defaults",
                             all ? "settings & drives" : "machine settings", Q2E_PROFILE_NAME);
                } else {
                    ESP_LOGE(TAG, "Failed to reset machine settings");
                }
            } else if (strncmp(line, "rw", 2) == 0 && (line[2] == '\0' || line[2] == ' ')) {
                unsigned bank = 0;
                if (sscanf(line + 2, "%u", &bank) == 1) {
                    uint8_t b = (uint8_t)(bank & 0x0F);
#ifndef Q2E_DEBUGGER
                    /* The bank latch is written by a halted DBG_POKE at $C073,
                     * which this image does not carry.  The no-argument form
                     * (the telemetry readback below) still works. */
                    ESP_LOGE(TAG, "RAMWorks bank %u: not settable without the debugger", b);
#else
                    esp_err_t e = a2_dbg_halt();
                    if (e == ESP_OK) {
                        e = a2_dbg_poke(0xC073, 0, 1, &b);
                        a2_dbg_cont();
                    }
                    ESP_LOGI(TAG, "RAMWorks bank %u: %s", b, esp_err_to_name(e));
#endif
                } else {
                    uint8_t f[Q2E_SPI_FRAME_LEN];
                    if (a2_last_frame_get(f))
                        ESP_LOGI(TAG, "RAMWorks bank: %u", (f[Q2E_TEL_OFF_MEM_STAT] >> 1) & 0x0F);
                    else
                        ESP_LOGE(TAG, "RAMWorks bank: no telemetry");
                }
            } else if (strcmp(line, "dbg") == 0 || strncmp(line, "dbg ", 4) == 0) {
#ifdef Q2E_DEBUGGER
                dbg_lock();
                dbg_line(line + 3);
                dbg_unlock();
#else
                /* Answered here so the error names the real cause (an unknown line
                 * is otherwise just ignored). */
                ESP_LOGE(TAG, "dbg: not built in the release image (use rev1-developer)");
#endif
            } else if (strcmp(line, "hgr") == 0 || strncmp(line, "mem ", 4) == 0) {
                /* Main RAM as hex ("mem <addr> <len>", or "hgr" for hi-res page 1): the only
                 * way to read memory or graphics without the web API.  "mem <addr> <len> 1": aux.
                 * While the CPU runs, the capture reads the display windows ($0400-$0BFF,
                 * $2000-$5FFF) and DDR3 aux RAM; the language card and the CPU-only main ranges
                 * are in U11, which the FPGA cannot reach while the CPU owns its address pins,
                 * so they read 00.  A halted DBG_PEEK can read U11 (src/debug_ctrl.v). */
                unsigned addr = 0x2000, len = 8192, aux = 0;
                if (line[0] == 'm') sscanf(line + 4, "%x %x %u", &addr, &len, &aux);
                addr &= 0xFFFFu;
                len = (len + 63) & ~63u;
                if (len == 0 || len > 65536u) len = 8192;   /* not a 2 GB malloc from a typo */
                if ((uint32_t)addr + len > 0x10000u) len = 0x10000u - addr;
                uint8_t *v = len ? malloc(len) : NULL;
                if (v && (aux ? a2_read_aux : a2_read_vram)((uint16_t)addr, v, len) == ESP_OK) {
                    /* Through dbg_say, so `mem` answers over /api/live as well as USB. */
                    char row[64 * 2 + 20];
                    for (unsigned i = 0; i < len; i += 64) {
                        int o = snprintf(row, sizeof row, "@%04X ", (unsigned)(addr + i));
                        for (unsigned j = 0; j < 64 && i + j < len; j++)
                            o += snprintf(row + o, sizeof row - (size_t)o, "%02X", v[i + j]);
                        snprintf(row + o, sizeof row - (size_t)o, "\r\n");
                        dbg_say(row);
                    }
                } else {
                    char msg[160];
                    snprintf(msg, sizeof msg, "mem: no live read at $%04X%s (capture covers the display windows; "
                             "U11 needs a halted DBG_PEEK)\r\n", addr, aux ? " aux" : "");
                    dbg_say(msg);
                }
                free(v);
            } else if (strcmp(line, "frame") == 0) {
                /* Hex dump of the last SPI frame the FPGA sent, four lines of
                 * sixteen bytes: the format cpu_min_read.py and
                 * sram_test_read.py parse.  Dumped before the telemetry
                 * magic check, so diagnostic images read too. */
                uint8_t f[Q2E_SPI_FRAME_LEN];
                if (!a2_last_frame_get(f)) {
                    ESP_LOGI(TAG, "no SPI frame received yet");
                } else {
                    char row[64];
                    copper_log_silence_push(); /* a log line in here would corrupt the frame */
                    for (int r = 0; r < Q2E_SPI_FRAME_LEN / 16; r++) {
                        char *o = row;
                        o += sprintf(o, "RX_FRAME:");
                        for (int c = 0; c < 16; c++) o += sprintf(o, " %02X", f[r * 16 + c]);
                        strcpy(o, "\r\n");
                        dbg_say(row);
                    }
                    uart_wait_tx_done(UART_NUM_0, pdMS_TO_TICKS(1000));
                    copper_log_silence_pop();
                }
            } else if (strcmp(line, "capture") == 0 || strncmp(line, "capture ", 8) == 0) {
                /* "capture" or "capture <dir>": the SD card; "capture usb": a frame on this port */
                const char *arg = line[7] ? line + 8 : NULL;
                if (arg && strcmp(arg, "usb") == 0) {
                    dbg_lock();
                    dbg_screen();
                    dbg_unlock();
                } else if (live && arg && *arg) {
                    dbg_say("USB only: custom capture directory\r\n");
                } else {
                    a2_screencap_t cap;
                    char path[192] = "";
                    esp_err_t err = a2_screencap_take(&cap);
                    if (err == ESP_OK) {
                        err = a2_screencap_save(&cap, (arg && *arg) ? arg : NULL, path, sizeof path);
                        if (err == ESP_OK) {
                            ESP_LOGI(TAG, "Screen captured: %s (%u bytes%s)", path, (unsigned)cap.len,
                                     cap.partial ? ", main half only" : "");
                            char row[A2_SCREEN_ROW];
                            for (int y = 0; y < 24 && (cap.video_mode & Q2E_TEL_VID_TEXT); y++) {
                                a2_screencap_text_row(&cap, y, row);
                                printf("| %s |\r\n", row);
                            }
                        }
                        a2_screencap_free(&cap);
                    }
                    if (err != ESP_OK) ESP_LOGE(TAG, "Screen capture failed (%s)", esp_err_to_name(err));
                }
            } else {
                /* Not a command: never a keystroke.  A mistyped or mangled line used to be
                 * typed into the running program.  `type <text>` is the one way in. */
                ESP_LOGW(TAG, "unknown console command (ignored; use 'type <text>' to type into the //e)");
            }
        }
    }
}

void fpga_serial_start(void)
{
    ESP_ERROR_CHECK(uart_driver_install(UART_NUM_0, 32 * 1024, 0, 0, NULL, 0));
    a2_live_init();
    xTaskCreate(task, "fpga_serial", 10240, NULL, 5, NULL);
    xTaskCreate(task, "live_console", 10240, (void *)1, 5, &s_live_task);
    ESP_LOGI(TAG, "listening for FPGA_SRAM / FPGA_FLASH or Apple //e commands on console");
}


