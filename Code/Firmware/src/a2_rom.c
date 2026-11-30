#include "a2_rom.h"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "a2_web_input.h"
#include "q2e_protocol.h"
#include "q2e_cards_cfg.h"
#include "splash_store.h"
#include <inttypes.h>
#include "esp_rom_crc.h"
#include "esp_heap_caps.h"

static const char *TAG = "copper_rom";

static bool s_rom_staged = false;
static char s_active_rom_set[64] = "None (no ROMs found)";

/* The ROMs live in SPIFFS as /spiffs/roms/<file>, uploaded and CRC-checked by
 * Tools/flash_bundle.py from the user's own dumps (the FPGA image carries none).
 * <file> is the roms.csv artifact name with .hex -> .rom. */
#define ROM_DIR "/spiffs/roms/"

typedef struct {
    uint8_t     rom_id;
    const char *name;
    const char *file;
    uint32_t    crc;        /* known good (q2e_cards_cfg.h, from roms.csv) */
    size_t      expected_size;
    int         card_bit;   /* Q2E_ACTIVE_CARDS_MASK bit of the card that needs it; -1 = motherboard */
} rom_spec_t;

/* Bits as in Tools/apply_profile.py CARD_MASK_BITS. */
enum { CARD_SSC = 0, CARD_DISK2 = 3, CARD_DIAG = 5, CARD_MOUSE = 6, CARD_TCLK = 7, CARD_GRAPPLER = 8, CARD_PCPI = 9, MOTHERBOARD = -1 };

static const rom_spec_t s_rom_specs[] = {
    { Q2E_ROM_ID_SYS,      "System ROM",         "apple2e_rom.rom",       Q2E_ROM_CRC_APPLE2E_ROM,       A2_ROM_SYS_SIZE,      MOTHERBOARD },
    { Q2E_ROM_ID_CHAR,     "Character Font ROM", "apple2e_char.rom",      Q2E_ROM_CRC_APPLE2E_CHAR,      A2_ROM_CHAR_SIZE,     MOTHERBOARD },
    { Q2E_ROM_ID_DISK2,    "Disk II Boot ROM",   "disk2_p5a.rom",         Q2E_ROM_CRC_DISK2_P5A,         A2_ROM_DISK2_SIZE,    CARD_DISK2 },
    { Q2E_ROM_ID_SSC,      "SSC ROM",            "ssc_rom.rom",           Q2E_ROM_CRC_SSC_ROM,           A2_ROM_SSC_SIZE,      CARD_SSC },
    { Q2E_ROM_ID_MOUSE,    "Mouse Card ROM",     "mouse_rom.rom",         Q2E_ROM_CRC_MOUSE_ROM,         A2_ROM_MOUSE_SIZE,    CARD_MOUSE },
    { Q2E_ROM_ID_TCLK,     "Thunderclock ROM",   "thunderclock_plus.rom", Q2E_ROM_CRC_THUNDERCLOCK_PLUS, A2_ROM_TCLK_SIZE,     CARD_TCLK },
    { Q2E_ROM_ID_DIAG_U11, "Diag Card U11 ROM",  "diag_u11.rom",          Q2E_ROM_CRC_DIAG_U11,          A2_ROM_DIAG_U11_SIZE, CARD_DIAG },
    { Q2E_ROM_ID_DIAG_U9,  "Diag Card U9 ROM",   "diag_u9.rom",           Q2E_ROM_CRC_DIAG_U9,           A2_ROM_DIAG_U9_SIZE,  CARD_DIAG },
    { Q2E_ROM_ID_GRAPPLER, "Grappler+ ROM",      "grappler_rom.rom",      Q2E_ROM_CRC_GRAPPLER_ROM,      A2_ROM_GRAPPLER_SIZE, CARD_GRAPPLER },
    { Q2E_ROM_ID_PCPI,     "PCPI Appli-Card ROM","pcpi_rom.rom",          Q2E_ROM_CRC_PCPI_ROM,          A2_ROM_PCPI_SIZE,     CARD_PCPI },
};

#define ROM_SPEC_COUNT (sizeof(s_rom_specs) / sizeof(s_rom_specs[0]))

esp_err_t a2_rom_stage_buffer(uint8_t rom_id, uint16_t base_addr, const uint8_t *data, size_t len)
{
    if (!data || len == 0) return ESP_ERR_INVALID_ARG;

    const size_t CHUNK_MAX = 56;
    size_t offset = 0;

    while (offset < len) {
        size_t chunk_len = len - offset;
        if (chunk_len > CHUNK_MAX) chunk_len = CHUNK_MAX;

        uint8_t pkt[5 + 56];
        pkt[0] = Q2E_CMD_ROM_STAGING;
        pkt[1] = rom_id;
        pkt[2] = (uint8_t)((base_addr + offset) & 0xFF);
        pkt[3] = (uint8_t)(((base_addr + offset) >> 8) & 0xFF);
        pkt[4] = (uint8_t)chunk_len;
        memcpy(&pkt[5], data + offset, chunk_len);

        esp_err_t err = ESP_FAIL;
        for (int retry = 0; retry < 50; retry++) {
            err = a2_send_raw_packet(pkt, 5 + chunk_len);
            if (err == ESP_OK) break;
            vTaskDelay(1);
        }

        if (err != ESP_OK) {
            ESP_LOGE(TAG, "Failed to send ROM chunk (id=%u, off=%u, len=%u)",
                     (unsigned)rom_id, (unsigned)offset, (unsigned)chunk_len);
            return err;
        }

        offset += chunk_len;
    }

    return ESP_OK;
}

static char s_fail[ROM_SPEC_COUNT][48]; /* "DISK II BOOT ROM - BAD CRC", one per ROM that failed */
static int  s_nfail;
static bool s_rom_fatal;       /* the CPU cannot run: the boot must not release it */

int a2_rom_fail_count(void) { return s_nfail; }
const char *a2_rom_fail_line(int i) { return i >= 0 && i < s_nfail ? s_fail[i] : ""; }
bool a2_rom_fatal(void) { return s_rom_fatal; }

static esp_err_t load_rom_payload(const rom_spec_t *spec, uint8_t *buf)
{
    char path[48];
    snprintf(path, sizeof path, ROM_DIR "%s", spec->file);
    FILE *f = fopen(path, "rb");
    if (!f) return ESP_ERR_NOT_FOUND;
    const size_t n = fread(buf, 1, spec->expected_size, f);
    fclose(f);
    if (n != spec->expected_size) {
        ESP_LOGW(TAG, "%s: %u bytes, want %u", path, (unsigned)n, (unsigned)spec->expected_size);
        return ESP_ERR_INVALID_SIZE;
    }
    const uint32_t crc = esp_rom_crc32_le(0, buf, n);
    if (crc != spec->crc) {
        ESP_LOGE(TAG, "%s: CRC %08" PRIX32 ", want %08" PRIX32 ": damaged or the wrong ROM",
                 path, crc, spec->crc);
        return ESP_ERR_INVALID_CRC;
    }
    ESP_LOGI(TAG, "Loaded %s from %s (CRC OK)", spec->name, path);
    return ESP_OK;
}

esp_err_t a2_rom_stage_boot(void)
{
    s_nfail = 0;
    s_rom_fatal = false;
    ESP_LOGI(TAG, "Staging this profile's ROMs into the FPGA...");
    if (!splash_store_init()) ESP_LOGE(TAG, "SPIFFS did not mount: no ROMs to stage");

    uint8_t *reusable_buf = heap_caps_malloc(A2_ROM_SYS_SIZE, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    if (!reusable_buf) reusable_buf = malloc(A2_ROM_SYS_SIZE);
    if (!reusable_buf) {
        ESP_LOGE(TAG, "Failed to allocate %u bytes staging buffer", A2_ROM_SYS_SIZE);
        s_rom_fatal = true;
        snprintf(s_fail[s_nfail++], sizeof s_fail[0], "ROM STAGING - OUT OF MEMORY");
        return ESP_ERR_NO_MEM;
    }

    int staged_count = 0;
    int wanted = 0;

    for (size_t i = 0; i < ROM_SPEC_COUNT; i++) {
        const rom_spec_t *spec = &s_rom_specs[i];
        if (spec->card_bit >= 0 && !((Q2E_ACTIVE_CARDS_MASK >> spec->card_bit) & 1)) continue;   /* not in this profile */
        wanted++;
        esp_err_t err = load_rom_payload(spec, reusable_buf);
        if (err == ESP_OK) {
            err = a2_rom_stage_buffer(spec->rom_id, 0, reusable_buf, spec->expected_size);
            if (err == ESP_OK) {
                staged_count++;
                if (spec->rom_id == Q2E_ROM_ID_SYS) {
                    s_rom_staged = true;
                    snprintf(s_active_rom_set, sizeof(s_active_rom_set), "Apple //e Enhanced 1984");
                }
            } else {
                ESP_LOGE(TAG, "Failed to stage %s into FPGA (err=%d)", spec->name, err);
            }
        } else {
            if (err == ESP_ERR_NOT_FOUND)
                ESP_LOGE(TAG, "%s missing (" ROM_DIR "%s): flash the bundle with its ROMs beside it",
                         spec->name, spec->file);
        }
        if (err != ESP_OK) {
            /* A blank system ROM or diagnostic card ROM (it owns the reset vector) leaves the CPU dead. */
            if (spec->card_bit == MOTHERBOARD && spec->rom_id == Q2E_ROM_ID_SYS) s_rom_fatal = true;
            if (spec->card_bit == CARD_DIAG) s_rom_fatal = true;
            if (s_nfail < (int)ROM_SPEC_COUNT)
                snprintf(s_fail[s_nfail++], sizeof s_fail[0], "%s - %s", spec->name,
                         err == ESP_ERR_NOT_FOUND ? "MISSING" : err == ESP_ERR_INVALID_CRC ? "BAD CRC"
                         : err == ESP_ERR_INVALID_SIZE ? "WRONG SIZE" : "NOT LOADED");
        }
    }

    free(reusable_buf);

    ESP_LOGI(TAG, "ROM staging complete: %d/%d ROMs this profile needs staged into FPGA",
             staged_count, wanted);
    return staged_count > 0 ? ESP_OK : ESP_ERR_NOT_FOUND;
}

bool a2_rom_is_staged(void)
{
    return s_rom_staged;
}

const char *a2_rom_active_set(void)
{
    return s_active_rom_set;
}
