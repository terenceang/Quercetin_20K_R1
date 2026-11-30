/*
 * a2_disk.h - Apple //e Disk Storage & SPI Streaming Manager
 *
 * Manages:
 *  - MicroSD images in /sdcard/Disks/
 *  - Persistent drive configuration in /sdcard/A2CONFIG.TXT
 *  - Slot 6 Disk II 5.25" WOZ upload into DDR3 Region 1 over 28.6 MHz SPI
 *  - Slot 7 ProDOS Hard Disk 32 MB block read/write across SPI
 */
#pragma once

#include <stdint.h>
#include <stdbool.h>
#include "esp_err.h"
#include "q2e_cards_cfg.h"

#ifdef __cplusplus
extern "C" {
#endif

/* The one folder disk images live in; the API, console and presets all build
 * paths from it instead of re-typing the literal. */
#define A2_DISKS_DIR   "/sdcard/Disks"

/* ProDOS HD block size.  The Apple //e text/hires RAM layout helpers live in
 * a2_screencap.h, next to the capturer that also uses them. */
#define A2_BLOCK_BYTES 512

/** Drive index in protocol bit order: 0..3 = S6D1, S6D2, S7D1, S7D2.
 *  This is the bit order of mount_failed and save_failed. */
static inline int a2_disk_index(int slot, int drive)
{
    return (slot == Q2E_SLOT_DISK2 ? 0 : 2) + (drive - 1);
}

typedef struct {
    /* Indexed by a2_disk_index(): 0..3 = S6D1, S6D2, S7D1, S7D2.
     * One array, so a drive's fields can never be updated for the wrong drive. */
    char     path[4][160];
    bool     mounted[4];
    uint32_t bytes[2];       /* slot 6, index drive-1: image file size */
    uint32_t blocks[2];      /* slot 7, index drive-1: 512-byte blocks */
    uint8_t  dsk_head;       /* current quarter-track under head */
    uint8_t  dbg_flags;
    uint8_t  dbg_tidx;
    /* What the Web UI used to guess at: bit 0..3 = S6D1, S6D2, S7D1, S7D2
     * failed to mount on the last attempt, and whether A2CONFIG.TXT was read. */
    uint8_t  mount_failed;
    bool     config_ok;
    uint8_t  save_failed;    /* bit 0..1 = S6D1, S6D2: its last save failed, being retried */
} a2_disk_status_t;

/**
 * @brief Initialize disk subsystem, parse /sdcard/A2CONFIG.TXT, mount images.
 */
esp_err_t a2_disk_init(void);

/** Wi-Fi result on the boot splash, while the CPU is still held in reset. */
void a2_disk_splash_wifi(bool connected);

/** NTP result on the boot splash, while the CPU is still held in reset. */
void a2_disk_splash_ntp(bool synced);

/** USB Host gamepad, keyboard, and mouse status icons on the boot splash. */
void a2_disk_splash_usb(bool gamepad, bool keyboard, bool mouse, bool fault);

/** The board's address (dotted IPv4) on the splash as digits and a QR code of
 *  its URL; a2_disk_boot() then holds the CPU until it has been up 5 s. */
void a2_disk_splash_ip(const char *ip);

/** A line under a splash bar (0 disk, 1 Wi-Fi, 2 time): where the user stands.
 *  The 720 x 480 splash only; the hi-res one has no room. */
void a2_disk_splash_note(int bar, const char *text);

/** The board's own access point on the 720 x 480 splash, when Wi-Fi failed:
 *  a join QR and the SSID, passphrase (the board's code) and address. */
void a2_disk_splash_ap(const char *ssid, const char *pass, const char *ip);

/** SPLASH= in A2CONFIG.TXT. A change takes effect on the next boot. */
bool a2_disk_splash_on(void);
void a2_disk_set_splash(bool on);

/** The splash artwork in use: 160 rows of 40 bytes in y order (6400 bytes).
 *  Reads the custom file from SPIFFS on first use, else the built-in copy. */
const uint8_t *a2_disk_splash_art(void);

/** The 720x480 paletted framebuffer splash (palette + RLE pairs from splash_fb.h). */
size_t a2_disk_splash_fb_rle(const uint8_t **pal, size_t *pal_bytes, const uint8_t **rle);

/** End of the boot splash: release the CPU to autoboot (S7, S6, then the prompt). */
void a2_disk_boot(void);

/** Show the "UPDATING... DO NOT TURN OFF." screen with profile info on the splash framebuffer. */
void a2_disk_update_screen(const char *target_profile);

/**
 * @brief Mount an image file to slot/drive.
 * @param slot 6 (Disk II) or 7 (ProDOS HD)
 * @param drive 1 or 2
 * @param path Full file path on SD card (e.g. "/sdcard/Disks/DOS33.woz")
 * @return ESP_ERR_NOT_FINISHED, here and from unmount: slot 6 is left as it was,
 *         because a floppy's writes could not be saved and DDR3 is their only copy.
 */
esp_err_t a2_disk_mount(int slot, int drive, const char *path);
esp_err_t a2_disk_mount_ro(int slot, int drive, const char *path, bool ro);

/**
 * @brief Unmount an image file.
 */
esp_err_t a2_disk_unmount(int slot, int drive);

/**
 * @brief Service pending HD block requests reported by FPGA telemetry.
 */
void a2_disk_service_telemetry(uint8_t flags, uint16_t wb_blk, uint8_t head, uint8_t dbg_flags, uint8_t dbg_tidx, bool has_dirty_map);

/** A floppy is being saved: the SPI task should not sit idle between frames. */
bool a2_disk_saving(void);
bool a2_disk_mounting(void);

/** Is this file in a drive?  Then it can't be replaced or removed. */
bool a2_disk_path_mounted(const char *path);

/** If `path` is mounted in Slot 6 with dirty blocks in DDR3, flush them to SD first. */
void a2_disk_flush_if_mounted(const char *path);

/** Read a chunk of a disk image file, synchronized with s_hd_mux if mounted in Slot 7. */
bool a2_disk_read_file_chunk(const char *path, long offset, size_t want, uint8_t *dst, size_t *out_got);

/** Fill `out_pkt[8]` with Q2E_CMD_DISK_CTRL when a resend is due (called from SPI task). */
bool a2_disk_ctrl_resend_due(uint8_t out_pkt[8]);

/**
 * @brief Get current disk status.
 */
void a2_disk_get_status(a2_disk_status_t *out);

/**
 * @brief Boot preset helper ("dos33", "prodos", "totalreplay").
 */
esp_err_t a2_disk_boot_preset(const char *preset);

/** Reset all 4 drives to the active profile's starting drive configuration and save A2CONFIG.TXT. */
esp_err_t a2_disk_reset_drives_to_profile(void);

/** Apply 4 drive image specs ("" = empty, "totalreplay", bare filename, or full path) and save A2CONFIG.TXT. */
esp_err_t a2_disk_apply_drives(const char *const specs[4]);

#ifdef __cplusplus
}
#endif
