/*
 * q2e_protocol.h - Inter-chip SPI link protocol definition (C side).
 *
 * This file and Code/RTL/src/q2e_protocol.vh are two mirrors of one wire
 * protocol: the FPGA is Verilog-only, so a single source cannot be included by
 * both.  Every Q2E_* name here must exist in the .vh with the same numeric
 * value; Tools/check_ssot.py enforces that, so edit both together.
 */
#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* SPI Physical & Frame Layer */
#define Q2E_SPI_FRAME_LEN              64
#define Q2E_SPI_MAGIC_BYTE             0xA2

/* SPI Command Opcodes (ESP32 MOSI -> FPGA) */
#define Q2E_CMD_POLL                   0x00
#define Q2E_CMD_KEY_MIN                0x01
#define Q2E_CMD_KEY_MAX                0x1E  /* 1..30: streaming keystroke bytes */
#define Q2E_CMD_DISK_CTRL              0x20  /* Disk mount / presence / size / status */
#define Q2E_CMD_RTC_SYNC               0x25  /* RTC time sync: [hundredths, sec, min, hr, dow, day, mon, yr, last write seq seen] */
#define Q2E_CMD_WOZ_CHUNK              0x30  /* Floppy WOZ stream chunk to DDR3 */
#define Q2E_CMD_HD_CHUNK               0x38  /* ProDOS Hard Disk 512B block chunk to DDR3 */
#define Q2E_CMD_DDR_READ               0x39  /* 16 words of a disk from DDR3, into the telemetry's data bytes */
#define Q2E_CMD_VRAM_CAP               0x40  /* Memory / VRAM capture request */
#define Q2E_CMD_SPLASH_DATA            0x41  /* Boot splash screen RAM write */
#define Q2E_CMD_SPLASH_MODE            0x42  /* Boot splash display mode override */
#define Q2E_CMD_VIDEO_CFG              0x43  /* HDMI video settings: byte 1 = vcfg */
#define Q2E_CMD_FB_CTRL                0x44  /* b1 bit0: 1 = show the 720 x 480 splash framebuffer (CPU held only) */
#define Q2E_CMD_FB_PAL                 0x46  /* b1 first palette index, b2 count (<= 20), then r,g,b per entry */
#define Q2E_CMD_SYS_RUN                0x45  /* b1 bit0: 1 = release the CPU, 0 = hold it.
                                              * A release first clears the //e warm-start
                                              * vector ($03F2-$03F4), so it is a cold boot. */
#define Q2E_CMD_ROM_STAGING            0x47  /* Dynamic ROM staging: b1 rom_id, b2/b3 addr lo/hi, b4 count, b5.. data */
#define Q2E_CMD_AUDIO_CFG              0x48  /* Audio settings: b1 bit0 = drive_sound, bit1 = analog_audio, bit2 = hdmi_audio */
#define Q2E_CMD_SPEED_CFG              0x49  /* CPU speed: b1 bits 1..0 = Q2E_SPD_*, bit2 = Q2E_SPD_SLOW_DISK */
#define Q2E_CMD_RAM_CFG                0x4A  /* RamWorks III size: b1 bits 2..0 = Q2E_RAM_* (0=64KB..6=16MB) */

/* RamWorks III memory size (Command 0x4A, Byte 1).  Masks $C073 bank writes to
 * the configured power-of-two bank count so Apple II software sees the selected
 * size (64 KB stock 80-col up to full 16 MB). */
#define Q2E_RAM_64K                    0x00  /* 64 KB  (1 bank,   mask 0x00) */
#define Q2E_RAM_256K                   0x01  /* 256 KB (4 banks,  mask 0x03) */
#define Q2E_RAM_512K                   0x02  /* 512 KB (8 banks,  mask 0x07) */
#define Q2E_RAM_1M                     0x03  /* 1 MB   (16 banks, mask 0x0F) */
#define Q2E_RAM_4M                     0x04  /* 4 MB   (64 banks, mask 0x3F) */
#define Q2E_RAM_8M                     0x05  /* 8 MB   (128 banks,mask 0x7F) */
#define Q2E_RAM_16M                    0x06  /* 16 MB  (256 banks,mask 0xFF, default) */
#define Q2E_RAM_COUNT                  0x07
#define Q2E_RAM_MASK                   0x07

/* CPU speed setting (Command 0x49, Byte 1).  The rate is taken at a cycle
 * boundary, so a change never cuts a PHI2 phase short; the slot and $C0xx
 * cycles stay at the 1.023 MHz Apple shape whatever this says. */
#define Q2E_SPD_1M                     0x00  /* 1.023 MHz: the stock //e (default) */
#define Q2E_SPD_358                    0x01  /* 3.58 MHz: TransWarp */
#define Q2E_SPD_716                    0x02  /* 7.16 MHz: TransWarp II / Zip Chip ceiling */
#define Q2E_SPD_COUNT                  0x03
#define Q2E_SPD_MASK                   0x03
#define Q2E_SPD_SLOW_DISK              0x04  /* hold 1.023 MHz while the Disk II motor runs (+1 s tail) */

/* Target ROM IDs for Q2E_CMD_ROM_STAGING */
#define Q2E_ROM_ID_SYS                 0x00  /* 16 KB System ROM ($C000-$FFFF, 14-bit addr) */
#define Q2E_ROM_ID_CHAR                0x01  /* 4 KB Character Font ROM (12-bit addr) */
#define Q2E_ROM_ID_DISK2               0x02  /* 256 B Slot 6 Disk II Boot ROM (8-bit addr) */
#define Q2E_ROM_ID_SSC                 0x03  /* 2 KB Slot 1 Super Serial Card ROM (11-bit addr) */
#define Q2E_ROM_ID_MOUSE               0x04  /* 2 KB Slot 4/2 Apple II Mouse Card ROM (11-bit addr) */
#define Q2E_ROM_ID_TCLK                0x05  /* 2 KB Slot 2 Thunderclock Plus ROM (11-bit addr) */
#define Q2E_ROM_ID_DIAG_U11            0x06  /* 4 KB Diagnostic Card U11 ($D000-$DFFF, 12-bit addr) */
#define Q2E_ROM_ID_DIAG_U9             0x07  /* 8 KB Diagnostic Card U9 ($E000-$FFFF, 13-bit addr) */
#define Q2E_ROM_ID_GRAPPLER            0x08  /* 4 KB Grappler+ ROM ($Cs00/$C800, 12-bit addr) */
#define Q2E_ROM_ID_PCPI                0x09  /* 2 KB PCPI Appli-Card Z-80 Boot ROM (11-bit addr) */

/* Input Protocol Leaders (embedded within keystroke stream) */
#define Q2E_PKT_LEADER_KEY             0xFE  /* [0xFE, ascii & 0x7F, buttons & 0x07] */
#define Q2E_PKT_LEADER_SPECIAL         0xFF  /* Subcommands: 0x01 gamepad, 0x03 reset, 0x04 keys up */
#define Q2E_PKT_SPECIAL_GAMEPAD        0x01
#define Q2E_PKT_SPECIAL_RESET          0x03
#define Q2E_PKT_SPECIAL_KEYS_UP        0x04
#define Q2E_PKT_SPECIAL_MOUSE          0x05  /* [0xFF, 0x05, buttons, dx, dy] */
/* Button bits and payload limits for input packets (input_controller.v). */
#define Q2E_PKT_BTN_PB0                0x01  /* Open Apple / Pushbutton 0 ($C061) */
#define Q2E_PKT_BTN_PB1                0x02  /* Solid Apple / Pushbutton 1 ($C062) */
#define Q2E_PKT_BTN_PB2                0x04  /* Pushbutton 2 ($C063) */
#define Q2E_PKT_BTN_MASK               0x07  /* bits 0..2 = PB0/PB1/PB2 */
#define Q2E_PKT_RESET_HELD             0x08  /* 0xFF 0x03 only: bit 3 = RESET held */
#define Q2E_PKT_MOUSE_BTN_MASK         0x03  /* 0xFF 0x05 only: bits 0..1 = mouse buttons */
#define Q2E_PKT_MOUSE_DELTA_MAX        127   /* 0xFF 0x05 signed delta clamp (-127..127) */
#define Q2E_PKT_PADDLE_CENTER          0x80  /* Paddle resting center (128) */

/* Telemetry Frame Offsets (FPGA MISO -> ESP32) */
#define Q2E_TEL_OFF_MAGIC              0
#define Q2E_TEL_OFF_STATUS             1
#define Q2E_TEL_OFF_LAST_KEY           2
#define Q2E_TEL_OFF_VIDEO_MODE         3
#define Q2E_TEL_OFF_DSK_HEAD           4
#define Q2E_TEL_OFF_DISK_FLAGS         5
#define Q2E_TEL_OFF_FL_WR_BLK_LO       6
#define Q2E_TEL_OFF_FL_WR_BLK_HI       7
#define Q2E_TEL_OFF_HD_RB_BLK_LO       8
#define Q2E_TEL_OFF_HD_RB_BLK_HI       9
#define Q2E_TEL_OFF_SYS_FLAGS          10
#define Q2E_TEL_OFF_DSK_DBG_FLAGS      11
#define Q2E_TEL_OFF_DSK_DBG_TIDX       12
#define Q2E_TEL_OFF_CAP_DBG_FLAGS      13
#define Q2E_TEL_OFF_CAP_ACK            14
#define Q2E_TEL_OFF_CAP_DBG_VAL        15
#define Q2E_TEL_OFF_CAP_DATA_START     16    /* first of 32 bytes of captured RAM */
#define Q2E_TEL_OFF_CAP_DATA_END       47
#define Q2E_TEL_OFF_CAP_DATA           16    /* the .vh's START, under this file's name */

/* Telemetry bytes 48..53: the DDR3 / CPU-bus diagnostic block (q2e.v). */
#define Q2E_TEL_OFF_DDR_DIAG_LO        48
#define Q2E_TEL_OFF_DDR_DIAG_MID       49
#define Q2E_TEL_OFF_DDR_DIAG_HI        50
#define Q2E_TEL_OFF_MEM_STAT           51    /* {m_busy, m_go, m_we, rw_bank[3:0], m_addr[16]} */
#define Q2E_TEL_OFF_MEM_ADDR_HI        52
#define Q2E_TEL_OFF_MEM_ADDR_LO        53

/* Telemetry bytes 54..63: the clock, for Copper to take a time the //e set (PRD 8.5).
 * The sequence byte comes at both ends: if the two differ, the frame straddled a write. */
#define Q2E_TEL_OFF_RTC_WR_SEQ         54
#define Q2E_TEL_OFF_RTC_TIME           55
#define Q2E_TEL_OFF_RTC_WR_SEQ2        63

/* Telemetry Byte 1: Status Flags */
#define Q2E_TEL_ST_KBD_STROBE          0x80  /* Keyboard strobe active */
#define Q2E_TEL_ST_AKD                 0x40  /* Any-Key-Down flag ($C010 bit 7) */
#define Q2E_TEL_ST_RESB                0x20  /* 65C02 RESB line state (high = running) */
#define Q2E_TEL_ST_PHI2                0x10  /* 65C02 PHI2 clock running */
/* Bits 3..0 are the CPU speed setting (only the present bit existed before):
 * bit 3 says the image has the 0x49 register at all, so an older bitstream
 * reads as "absent" rather than as "1.023 MHz". */
#define Q2E_TEL_ST_SPD_PRESENT         0x08
#define Q2E_TEL_ST_SLOW_DISK           0x04  /* the FPGA holds the disk auto-slow on */
#define Q2E_TEL_ST_SPD_MASK            0x03
#define Q2E_TEL_ST_SPD_SHIFT           0

/* Telemetry Byte 3: Video Modes */
#define Q2E_TEL_VID_TEXT               0x80  /* 1: Text mode, 0: Graphics mode */
#define Q2E_TEL_VID_MIXED              0x40  /* 1: Mixed mode (graphics + 4 lines text) */
#define Q2E_TEL_VID_PAGE2              0x20  /* 1: Page 2, 0: Page 1 */
#define Q2E_TEL_VID_HIRES              0x10  /* 1: Hi-Res, 0: Lo-Res */
#define Q2E_TEL_VID_COL80              0x08  /* 1: 80 columns, 0: 40 columns */
#define Q2E_TEL_VID_ALTCHAR            0x04  /* 1: Alternate character set */
#define Q2E_TEL_VID_DHIRES             0x02  /* 1: Double Hi-Res active */
#define Q2E_TEL_VID_80STORE            0x01  /* 1: 80STORE active */

/* Telemetry Byte 5: Disk & ProDOS Activity */
#define Q2E_TEL_FLAG_DSK_DIRTY1        0x80  /* Disk II drive 2 written since the last clear */
#define Q2E_TEL_FLAG_DSK_DIRTY0        0x40  /* Disk II drive 1 written since the last clear */
#define Q2E_TEL_FLAG_HD_WB_GO          0x20  /* ProDOS HD: this block to the card, then answer with 0x38 */
#define Q2E_TEL_FLAG_HD_RB_DRV         0x10  /* ProDOS HD target drive (0=drive 1, 1=drive 2) */
#define Q2E_TEL_FLAG_HD_RB_GO          0x08  /* ProDOS HD block read request from Apple II */
/* Pairing fields, revision 1.  Byte 5 bit 1 says which bitstream this is (the
 * developer image carries the hardware debugger); byte 10 bit 6 says the image
 * carries these fields at all, so an older image (0 here and 0 there) is never
 * mistaken for a mismatch.  The firmware compares them on the first telemetry
 * frame instead of leaving a wrong pairing to look like a hardware fault. */
#define Q2E_TEL_FLAG_FB_PRESENT        0x04  /* 1: this image has the splash framebuffer (0x44, 0x46, HD flag FB) */
#define Q2E_TEL_FLAG_IMAGE_DEVELOPER   0x02  /* 1: q2e_developer (has debug_ctrl) */
#define Q2E_TEL_FLAG_DDR_RD_BUSY       0x01  /* The last 0x39 is still reading; data bytes not ready */

/* Telemetry Byte 10: System Flags */
#define Q2E_TEL_SYS_DDR_READY          0x80  /* DDR3 controller calibrated and ready */
#define Q2E_TEL_SYS_VERSIONED          0x40  /* 1: this image carries the pairing fields */
#define Q2E_TEL_SYS_VCFG_PRESENT       0x20  /* this FPGA image has the 0x43 video register */
#define Q2E_TEL_SYS_VCFG_MASK          0x1F  /* the latched vcfg byte (echo) */

/* Video settings (Command 0x43, Byte 1): vcfg = {3'b0, scanl[1:0], vmode[2:0]} */
#define Q2E_VCFG_VMODE_MASK            0x07
#define Q2E_VCFG_SCANL_MASK            0x18
#define Q2E_VCFG_SCANL_SHIFT           3
#define Q2E_VMODE_OFF                  0x00  /* sharp colour, green text */
#define Q2E_VMODE_COLOR_TV             0x01
#define Q2E_VMODE_GREEN                0x02
#define Q2E_VMODE_AMBER                0x03
#define Q2E_VMODE_WHITE                0x04  /* 5..7 decode as Off */

/* Disk II Upload Flags (Command 0x30, Byte 6) */
#define Q2E_DSK_UP_FLAG_LAST           0x01
#define Q2E_DSK_UP_FLAG_RO             0x02
#define Q2E_DSK_UP_FLAG_BAD            0x04

/* ProDOS HD Stream Flags (Command 0x38, Byte 6) */
#define Q2E_HD_FLAG_LAST               0x01
#define Q2E_HD_FLAG_ERR                0x02
#define Q2E_HD_FLAG_FB                 0x04  /* the chunk is splash framebuffer words: word {blk, word_off} */

/* DDR3 Read Flags (Command 0x39, Byte 1) */
#define Q2E_DDR_RD_DRIVE               0x01
#define Q2E_DDR_RD_FLOPPY              0x02
#define Q2E_DDR_RD_CLEAR_DIRTY         0x04
#define Q2E_DDR_RD_DIRTY_MAP           0x08  /* read & clear 16 words (256 blocks) of floppy dirty bitmap */

/* Telemetry Byte 7 (Q2E_TEL_OFF_FL_WR_BLK_HI) capability & status bits */
#define Q2E_TEL_FL_DIRTY_MAP           0x20  /* 1: FPGA has Q2E_DDR_RD_DIRTY_MAP */
#define Q2E_TEL_FLHI_CHUNK_BUSY        0x10  /* 1: WOZ (0x30) or HD (0x38) chunk buffer still draining to DDR3 */

/* Debugger run control (Documents/Designs/debugger_design.md 5.1, 5.2).  One
 * contiguous opcode block; payload bytes are numbered from 1 in the frames.
 * The telemetry side rides the capture window (bytes 16..47) behind a mode
 * bit, the same way Q2E_CMD_DDR_READ re-points that window at its readback
 * buffer: the 64-byte frame is fully allocated, so no new frame offsets
 * exist -- byte values below are indices INTO the debug-mode window. */
/* Debugger commands (0x50-0x58).  Every DBG command carries at least one
 * payload byte (ignored where unused): the dispatcher strokes the FSM when
 * the command's last payload byte lands. */
#define Q2E_CMD_DBG_HALT               0x50  /* halt at the next fetch */
#define Q2E_CMD_DBG_CONT               0x51  /* resume (trampoline-aware) */
#define Q2E_CMD_DBG_STEP               0x52  /* b1: 0 = instruction, 1 = cycle */
#define Q2E_CMD_DBG_BP_SET             0x53  /* b1 slot, b2/b3 addr lo/hi, b4 {bit1 sync_only, bit0 rwb(read=1)} */
#define Q2E_CMD_DBG_BP_CLR             0x54  /* b1 slot (0xFF = all) */
#define Q2E_CMD_DBG_PEEK               0x55  /* b1/b2 addr lo/hi, b3 bank, b4 len 1..16 */
#define Q2E_CMD_DBG_POKE               0x56  /* b1/b2 addr lo/hi, b3 bank, b4 len 1..8, b5..b12 data (always 8 bytes, low first) */
#define Q2E_CMD_DBG_TRACE              0x57  /* b1: bit0 arm/restart, bit1 start the drain; b1=0x04 stops a drain, b1=0x00 disarms */
#define Q2E_CMD_DBG_REGS               0x58  /* refresh the register state image */

/* DBG_POKE/DBG_PEEK bank (byte 3).  The window banks share the aux bit: the
 * window/aux split is address-decided in a2_bus, the debugger's bit only
 * forces aux. */
#define Q2E_DBG_BANK_MAIN              0x00  /* U11 / whatever the soft switches say */
#define Q2E_DBG_BANK_AUX               0x01  /* aux RAM forced */
#define Q2E_DBG_BANK_WIN_MAIN          0x02  /* display window, main */
#define Q2E_DBG_BANK_WIN_AUX           0x03  /* display window, aux */

/* Telemetry byte 13 bits 3..0 are free; bit 3 re-points the capture window
 * (Q2E_TEL_OFF_CAP_DATA_START..END) at the debug stream. */
#define Q2E_TEL_CAPF_DBG_SEL           0x08

/* Debug-mode window layout: indices from Q2E_TEL_OFF_CAP_DATA_START. */
#define Q2E_TEL_DBG_STATUS             0     /* see Q2E_TEL_DBG_ST_* */
#define Q2E_TEL_DBG_PC_HI              1     /* PC at the halt (address bus) */
#define Q2E_TEL_DBG_PC_LO              2
#define Q2E_TEL_DBG_REGS_BASE          3     /* $01xx low byte of the image */
#define Q2E_TEL_DBG_REGS               4     /* first of 8 image bytes (4..11) */
#define Q2E_TEL_DBG_PEEK               12    /* first of up to 16 peek bytes (12..27) */
#define Q2E_TEL_DBG_PEEK_LEN           28    /* valid bytes at PEEK (0 = none) */
#define Q2E_TEL_DBG_TRACE_ARM          29    /* DBG_TRACE echo */
#define Q2E_TEL_DBG_SEQ                30    /* increments on every DBG command */

/* Trace-drain layout: while a DBG_TRACE drain is streaming, the same window
 * (indices 0..31) carries the ring instead of the status/regs/peek bytes.
 * 4096 entries x 5 bytes = 683 frames; frame byte 1's count says when it is
 * done (0).  An entry is {a_lo, a_hi, d, flags, 0} and the flag bits are
 * Q2E_TEL_DBG_TRF_*. */
#define Q2E_TEL_DBG_TRACE_HDR          0     /* {1'b1 streaming, trace_armed, seq[5:0]} */
#define Q2E_TEL_DBG_TRACE_CNT          1     /* entries in this frame (0..6; 0 = done) */
#define Q2E_TEL_DBG_TRACE_DATA         2     /* first entry byte (2..31) */
#define Q2E_TEL_DBG_TRF_RWBN           0x00  /* flags[7]: 0 = read cycle, 1 = write */
#define Q2E_TEL_DBG_TRF_SYNC           0x40  /* flags[6]: an opcode fetch */
#define Q2E_TEL_DBG_TRF_HELD           0x20  /* flags[5]: the cycle was DDR3-held */
#define Q2E_TEL_DBG_TRF_CATCH          0x10  /* flags[4]: the cycle the debugger caught */

/* Q2E_TEL_DBG_STATUS bits */
#define Q2E_TEL_DBG_ST_PARKED          0x80  /* bus master (BE low, PHI2 parked) */
#define Q2E_TEL_DBG_ST_TRAMP           0x40  /* parked in the spin; image ready */
#define Q2E_TEL_DBG_ST_BP_HIT          0x20  /* the halt came from a breakpoint */
#define Q2E_TEL_DBG_ST_TRACE           0x10  /* trace armed (ring: see design 6) */
#define Q2E_TEL_DBG_ST_HALTED          0x08  /* RDY asserted */
#define Q2E_TEL_DBG_ST_SYNC            0x04  /* SYNC pin, registered */
#define Q2E_TEL_DBG_ST_ACTIVE          0x02  /* SYNC edges seen recently */
#define Q2E_TEL_DBG_ST_EN              0x01  /* debug session armed */

/* The trampoline's soft switch (design 4.2): a $C040 read returns
 * {bit7 go_flag, 7'b0}, decoded unconditionally. */
#define Q2E_DBG_GO_ADDR                0xC040

/* ---------------------------------------------------------------------------
 * Super Serial Card (slot 1 or 2 by profile): a 6551 ACIA with card-side
 * FIFOs, bridged to the Copper virtual modem (PRD 15.2, FR4.1/FR4.2).  The
 * 6551 is at +$8 of the slot's 16 bytes as on the real card; +$1/+$2 are its
 * DIP switch blocks.  The 341-0065 card ROM is staged by Copper
 * (Q2E_ROM_ID_SSC).
 * ------------------------------------------------------------------------- */
#define Q2E_CMD_SSC_TX                 0x60  /* b1 = count 1..28, b2..b29 = bytes into the card's RX FIFO */
#define Q2E_CMD_SSC_RX                 0x61  /* answer in the window: count, status, cmd, ctrl, data (see below) */
#define Q2E_CMD_SSC_LINE               0x62  /* b1 = modem status lines {.., DSR, DCD} */
#define Q2E_CMD_PRN_READ               0x65  /* answer in the window: b0 count (0..28), b1..b28 printer data */
#define Q2E_PRN_WIN_DATA_MAX           28
#define Q2E_TEL_DSKF_PRN_DATA          0x08  /* bit 3 in Q2E_TEL_OFF_DSK_DBG_FLAGS: printer FIFO has bytes */
#define Q2E_TEL_DSKF_ACFG_PRESENT      0x04  /* bit 2 in Q2E_TEL_OFF_DSK_DBG_FLAGS: FPGA supports 0x48 */
#define Q2E_TEL_DSKF_ACFG_MASK         0x03  /* bits 1..0 in Q2E_TEL_OFF_DSK_DBG_FLAGS: {analog_audio, drive_sound} */
#define Q2E_TEL_FLHI_HDMI_AUDIO_PRESENT 0x40 /* bit 6 in Q2E_TEL_OFF_FL_WR_BLK_HI: FPGA supports acfg[2] */
#define Q2E_TEL_FLHI_HDMI_AUDIO        0x80  /* bit 7 in Q2E_TEL_OFF_FL_WR_BLK_HI: echoes acfg[2] */
#define Q2E_ACFG_DRIVE_SOUND           0x01
#define Q2E_ACFG_ANALOG_AUDIO          0x02
#define Q2E_ACFG_HDMI_AUDIO            0x04
#define Q2E_ACFG_MASK                  0x07
#define Q2E_ACFG_DEFAULT               0x07

/* 0x61 readback, indices from Q2E_TEL_OFF_CAP_DATA_START. */
#define Q2E_SSC_WIN_COUNT              0     /* bytes valid at DATA (0..28) */
#define Q2E_SSC_WIN_STATUS             1     /* 6551 status register */
#define Q2E_SSC_WIN_CMD                2     /* 6551 command register (DTR, IRD, TIC, echo, parity) */
#define Q2E_SSC_WIN_CTRL               3     /* 6551 control register (baud, word length) */
#define Q2E_SSC_WIN_DATA               4     /* first byte (4..31), popped from the card's TX FIFO */
#define Q2E_SSC_WIN_DATA_MAX           28

/* 0x62 line bits (1 = asserted, the 6551 status polarity). */
#define Q2E_SSC_LINE_DCD               0x01
#define Q2E_SSC_LINE_DSR               0x02

/* Telemetry byte 13 (Q2E_TEL_OFF_CAP_DBG_FLAGS), the three low bits that the
 * capture flags leave free.  PRESENT tells Copper the image has the card, TX
 * says the card holds bytes for it, ATTN that DTR/baud changed since the last
 * 0x61 read. */
#define Q2E_TEL_CAPF_SSC_PRESENT       0x01
#define Q2E_TEL_CAPF_SSC_TX            0x02
#define Q2E_TEL_CAPF_SSC_ATTN          0x04

/* 6551 status register (read at +1). */
#define Q2E_SSC_ST_IRQ                 0x80  /* an interrupt condition is latched */
#define Q2E_SSC_ST_DSR                 0x40  /* DSR high (not ready; active low) */
#define Q2E_SSC_ST_DCD                 0x20  /* DCD high (not ready; active low) */
#define Q2E_SSC_ST_TDRE                0x10  /* transmitter holds room for a byte */
#define Q2E_SSC_ST_RDRF                0x08  /* a received byte is waiting */
#define Q2E_SSC_ST_OVRN                0x04  /* receive overrun (cleared by a status read) */
#define Q2E_SSC_ST_FE                  0x02  /* framing error (never set: bytes are framed here) */
#define Q2E_SSC_ST_PE                  0x01  /* parity error (never set: bytes are framed here) */

/* 6551 command register (read/write at +2). */
#define Q2E_SSC_CMD_DTR                0x01  /* DTR; also enables the receiver */
#define Q2E_SSC_CMD_IRD                0x02  /* 1 = receiver/line interrupt disabled */
#define Q2E_SSC_CMD_TIC                0x0C  /* transmitter control: 01 = TX interrupt on, else RTS/break */
#define Q2E_SSC_CMD_ECHO               0x10

#ifdef __cplusplus
}
#endif
