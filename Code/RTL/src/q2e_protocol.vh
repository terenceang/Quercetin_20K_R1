// ============================================================================
// q2e_protocol.vh - Canonical inter-chip SPI link protocol definition (Verilog)
// Single Source of Truth (SSOT) between Gowin FPGA gateware and ESP32 Copper MCU.
// ============================================================================

// Localparams, so include it inside each module that needs it.  No include guard:
// a guard would leave every module after the first without the names.

// Frame Constants
localparam Q2E_SPI_FRAME_LEN              = 64;
localparam [7:0] Q2E_SPI_MAGIC_BYTE       = 8'hA2;

// SPI Command Opcodes (ESP32 MOSI -> FPGA)
localparam [7:0] Q2E_CMD_POLL             = 8'h00;
localparam [7:0] Q2E_CMD_KEY_MIN          = 8'h01;
localparam [7:0] Q2E_CMD_KEY_MAX          = 8'h1E;
localparam [7:0] Q2E_CMD_DISK_CTRL        = 8'h20;
localparam [7:0] Q2E_CMD_RTC_SYNC         = 8'h25;
localparam [7:0] Q2E_CMD_WOZ_CHUNK        = 8'h30;
localparam [7:0] Q2E_CMD_HD_CHUNK         = 8'h38;
localparam [7:0] Q2E_CMD_DDR_READ         = 8'h39;
localparam [7:0] Q2E_CMD_VRAM_CAP         = 8'h40;
localparam [7:0] Q2E_CMD_SPLASH_DATA      = 8'h41;
localparam [7:0] Q2E_CMD_SPLASH_MODE      = 8'h42;
localparam [7:0] Q2E_CMD_VIDEO_CFG        = 8'h43;
localparam [7:0] Q2E_CMD_FB_CTRL          = 8'h44;  // b1 bit0: 1 = show the 720 x 480 splash framebuffer (CPU held only)
localparam [7:0] Q2E_CMD_FB_PAL           = 8'h46;  // b1 first palette index, b2 count (<= 20), then r,g,b per entry
localparam [7:0] Q2E_CMD_SYS_RUN          = 8'h45;  // b1 bit0: 1 = release the CPU, 0 = hold it
                                                    // (a release first clears $03F2-$03F4: cold boot)
localparam [7:0] Q2E_CMD_ROM_STAGING      = 8'h47;  // Dynamic ROM staging: b1 rom_id, b2/b3 addr lo/hi, b4 count, b5.. data
localparam [7:0] Q2E_CMD_AUDIO_CFG        = 8'h48;  // Audio settings: b1 bit0 = drive_sound, bit1 = analog_audio, bit2 = hdmi_audio
localparam [7:0] Q2E_CMD_SPEED_CFG        = 8'h49;  // CPU speed: b1 bits 1..0 = Q2E_SPD_*, bit2 = Q2E_SPD_SLOW_DISK
localparam [7:0] Q2E_CMD_RAM_CFG          = 8'h4A;  // RamWorks III size: b1 bits 2..0 = Q2E_RAM_* (0=64KB..6=16MB)

// RamWorks III memory size (Command 0x4A, Byte 1).  Masks $C073 bank writes to
// the configured power-of-two bank count so Apple II software sees the selected
// size (64 KB stock 80-col up to full 16 MB).
localparam [7:0] Q2E_RAM_64K              = 8'h00;  // 64 KB  (1 bank,   mask 0x00)
localparam [7:0] Q2E_RAM_256K             = 8'h01;  // 256 KB (4 banks,  mask 0x03)
localparam [7:0] Q2E_RAM_512K             = 8'h02;  // 512 KB (8 banks,  mask 0x07)
localparam [7:0] Q2E_RAM_1M               = 8'h03;  // 1 MB   (16 banks, mask 0x0F)
localparam [7:0] Q2E_RAM_4M               = 8'h04;  // 4 MB   (64 banks, mask 0x3F)
localparam [7:0] Q2E_RAM_8M               = 8'h05;  // 8 MB   (128 banks,mask 0x7F)
localparam [7:0] Q2E_RAM_16M              = 8'h06;  // 16 MB  (256 banks,mask 0xFF, default)
localparam [7:0] Q2E_RAM_COUNT            = 8'h07;
localparam [7:0] Q2E_RAM_MASK             = 8'h07;

// CPU speed setting (Command 0x49, Byte 1).  The rate is taken at a cycle
// boundary, so a change never cuts a PHI2 phase short; the slot and $C0xx
// cycles stay at the 1.023 MHz Apple shape whatever this says.
localparam [7:0] Q2E_SPD_1M               = 8'h00;  // 1.023 MHz: the stock //e (default)
localparam [7:0] Q2E_SPD_358              = 8'h01;  // 3.58 MHz: TransWarp
localparam [7:0] Q2E_SPD_716              = 8'h02;  // 7.16 MHz: TransWarp II / Zip Chip ceiling
localparam [7:0] Q2E_SPD_COUNT            = 8'h03;
localparam [7:0] Q2E_SPD_MASK             = 8'h03;
localparam [7:0] Q2E_SPD_SLOW_DISK        = 8'h04;  // hold 1.023 MHz while the Disk II motor runs (+1 s tail)

// Target ROM IDs for Q2E_CMD_ROM_STAGING:
localparam [7:0] Q2E_ROM_ID_SYS           = 8'h00;  // 16 KB System ROM ($C000-$FFFF, 14-bit addr)
localparam [7:0] Q2E_ROM_ID_CHAR          = 8'h01;  // 4 KB Character Font ROM (12-bit addr)
localparam [7:0] Q2E_ROM_ID_DISK2         = 8'h02;  // 256 B Slot 6 Disk II Boot ROM (8-bit addr)
localparam [7:0] Q2E_ROM_ID_SSC           = 8'h03;  // 2 KB Slot 1 Super Serial Card ROM (11-bit addr)
localparam [7:0] Q2E_ROM_ID_MOUSE         = 8'h04;  // 2 KB Slot 4/2 Apple II Mouse Card ROM (11-bit addr)
localparam [7:0] Q2E_ROM_ID_TCLK          = 8'h05;  // 2 KB Slot 2 Thunderclock Plus ROM (11-bit addr)
localparam [7:0] Q2E_ROM_ID_DIAG_U11      = 8'h06;  // 4 KB Diagnostic Card U11 ($D000-$DFFF, 12-bit addr)
localparam [7:0] Q2E_ROM_ID_DIAG_U9       = 8'h07;  // 8 KB Diagnostic Card U9 ($E000-$FFFF, 13-bit addr)
localparam [7:0] Q2E_ROM_ID_GRAPPLER      = 8'h08;  // 4 KB Grappler+ ROM ($Cs00/$C800, 12-bit addr)
localparam [7:0] Q2E_ROM_ID_PCPI          = 8'h09;  // 2 KB PCPI Appli-Card Z-80 Boot ROM (11-bit addr)

// Input Protocol Leaders (embedded in keystroke stream)
localparam [7:0] Q2E_PKT_LEADER_KEY       = 8'hFE;
localparam [7:0] Q2E_PKT_LEADER_SPECIAL   = 8'hFF;
localparam [7:0] Q2E_PKT_SPECIAL_GAMEPAD  = 8'h01;
localparam [7:0] Q2E_PKT_SPECIAL_RESET    = 8'h03;
localparam [7:0] Q2E_PKT_SPECIAL_KEYS_UP  = 8'h04;
localparam [7:0] Q2E_PKT_SPECIAL_MOUSE    = 8'h05;  // 0xFF 0x05 <buttons> <dx> <dy>
// Button bits and payload limits for input packets (input_controller.v).
localparam [7:0] Q2E_PKT_BTN_PB0          = 8'h01;   // Open Apple / Pushbutton 0 ($C061)
localparam [7:0] Q2E_PKT_BTN_PB1          = 8'h02;   // Solid Apple / Pushbutton 1 ($C062)
localparam [7:0] Q2E_PKT_BTN_PB2          = 8'h04;   // Pushbutton 2 ($C063)
localparam [7:0] Q2E_PKT_BTN_MASK         = 8'h07;   // bits 0..2 = PB0/PB1/PB2
localparam [7:0] Q2E_PKT_RESET_HELD       = 8'h08;   // 0xFF 0x03 only: bit 3 = RESET held
localparam [7:0] Q2E_PKT_MOUSE_BTN_MASK   = 8'h03;   // 0xFF 0x05 only: bits 0..1 = mouse buttons
localparam [7:0] Q2E_PKT_MOUSE_DELTA_MAX  = 8'd127;  // 0xFF 0x05 signed delta clamp (-127..127)
localparam [7:0] Q2E_PKT_PADDLE_CENTER    = 8'h80;   // Paddle resting center (128)

// Telemetry Offsets
localparam [5:0] Q2E_TEL_OFF_MAGIC        = 6'd0;
localparam [5:0] Q2E_TEL_OFF_STATUS       = 6'd1;
localparam [5:0] Q2E_TEL_OFF_LAST_KEY     = 6'd2;
localparam [5:0] Q2E_TEL_OFF_VIDEO_MODE   = 6'd3;
localparam [5:0] Q2E_TEL_OFF_DSK_HEAD     = 6'd4;
localparam [5:0] Q2E_TEL_OFF_DISK_FLAGS   = 6'd5;
localparam [5:0] Q2E_TEL_OFF_FL_WR_BLK_LO = 6'd6;
localparam [5:0] Q2E_TEL_OFF_FL_WR_BLK_HI = 6'd7;
localparam [5:0] Q2E_TEL_OFF_HD_RB_BLK_LO = 6'd8;
localparam [5:0] Q2E_TEL_OFF_HD_RB_BLK_HI = 6'd9;
localparam [5:0] Q2E_TEL_OFF_SYS_FLAGS    = 6'd10;
localparam [5:0] Q2E_TEL_OFF_DSK_DBG_FLAGS= 6'd11;
localparam [5:0] Q2E_TEL_OFF_DSK_DBG_TIDX = 6'd12;
localparam [5:0] Q2E_TEL_OFF_CAP_DBG_FLAGS= 6'd13;
localparam [5:0] Q2E_TEL_OFF_CAP_ACK      = 6'd14;
localparam [5:0] Q2E_TEL_OFF_CAP_DBG_VAL  = 6'd15;
localparam [5:0] Q2E_TEL_OFF_CAP_DATA_START = 6'd16;
localparam [5:0] Q2E_TEL_OFF_CAP_DATA_END   = 6'd47;
localparam [5:0] Q2E_TEL_OFF_CAP_DATA     = 6'd16;   // same as START, the C header's name

// Telemetry bytes 48..53: the DDR3 / CPU-bus diagnostic block (see q2e.v).
localparam [5:0] Q2E_TEL_OFF_DDR_DIAG_LO  = 6'd48;
localparam [5:0] Q2E_TEL_OFF_DDR_DIAG_MID = 6'd49;
localparam [5:0] Q2E_TEL_OFF_DDR_DIAG_HI  = 6'd50;
localparam [5:0] Q2E_TEL_OFF_MEM_STAT     = 6'd51;
localparam [5:0] Q2E_TEL_OFF_MEM_ADDR_HI  = 6'd52;
localparam [5:0] Q2E_TEL_OFF_MEM_ADDR_LO  = 6'd53;

// Telemetry bytes 54..63: the clock, for Copper to take a time the //e set (PRD 8.5).
// The sequence byte comes at both ends: if the two differ, the frame straddled a write.
localparam [5:0] Q2E_TEL_OFF_RTC_WR_SEQ   = 6'd54;
localparam [5:0] Q2E_TEL_OFF_RTC_TIME     = 6'd55;
localparam [5:0] Q2E_TEL_OFF_RTC_WR_SEQ2  = 6'd63;

// Telemetry Byte 1: Status Flags
localparam [7:0] Q2E_TEL_ST_KBD_STROBE    = 8'h80;
localparam [7:0] Q2E_TEL_ST_AKD           = 8'h40;
localparam [7:0] Q2E_TEL_ST_RESB          = 8'h20;
localparam [7:0] Q2E_TEL_ST_PHI2          = 8'h10;
// Bits 3..0 are the CPU speed setting: bit 3 says the image has the 0x49
// register at all, so an older bitstream reads as "absent", not as 1.023 MHz.
localparam [7:0] Q2E_TEL_ST_SPD_PRESENT   = 8'h08;
localparam [7:0] Q2E_TEL_ST_SLOW_DISK     = 8'h04;   // the FPGA holds the disk auto-slow on
localparam [7:0] Q2E_TEL_ST_SPD_MASK      = 8'h03;
localparam       Q2E_TEL_ST_SPD_SHIFT     = 0;

// Telemetry Byte 3: Video Modes
localparam [7:0] Q2E_TEL_VID_TEXT         = 8'h80;
localparam [7:0] Q2E_TEL_VID_MIXED        = 8'h40;
localparam [7:0] Q2E_TEL_VID_PAGE2        = 8'h20;
localparam [7:0] Q2E_TEL_VID_HIRES        = 8'h10;
localparam [7:0] Q2E_TEL_VID_COL80        = 8'h08;
localparam [7:0] Q2E_TEL_VID_ALTCHAR      = 8'h04;
localparam [7:0] Q2E_TEL_VID_DHIRES       = 8'h02;
localparam [7:0] Q2E_TEL_VID_80STORE      = 8'h01;

// Telemetry Byte 5: Disk & ProDOS Activity
localparam [7:0] Q2E_TEL_FLAG_DSK_DIRTY1  = 8'h80;
localparam [7:0] Q2E_TEL_FLAG_DSK_DIRTY0  = 8'h40;
localparam [7:0] Q2E_TEL_FLAG_HD_WB_GO    = 8'h20;
localparam [7:0] Q2E_TEL_FLAG_HD_RB_DRV   = 8'h10;
localparam [7:0] Q2E_TEL_FLAG_HD_RB_GO    = 8'h08;
// Pairing fields, revision 1.  Byte 5 bit 1 is which bitstream this is; byte 10
// bit 6 says the image carries the fields at all (0 = an image older than them).
localparam [7:0] Q2E_TEL_FLAG_FB_PRESENT      = 8'h04;  // 1: this image has the splash framebuffer
localparam [7:0] Q2E_TEL_FLAG_IMAGE_DEVELOPER = 8'h02;
localparam [7:0] Q2E_TEL_FLAG_DDR_RD_BUSY = 8'h01;

// Telemetry Byte 10: System Flags
localparam [7:0] Q2E_TEL_SYS_DDR_READY    = 8'h80;
localparam [7:0] Q2E_TEL_SYS_VERSIONED    = 8'h40;   // this image carries the pairing fields
localparam [7:0] Q2E_TEL_SYS_VCFG_PRESENT = 8'h20;   // this image has the 0x43 video register
localparam [7:0] Q2E_TEL_SYS_VCFG_MASK    = 8'h1F;   // the latched vcfg byte (echo)

// Video settings (Command 0x43, Byte 1): vcfg = {3'b0, scanl[1:0], vmode[2:0]}
localparam [7:0] Q2E_VCFG_VMODE_MASK      = 8'h07;
localparam [7:0] Q2E_VCFG_SCANL_MASK      = 8'h18;
localparam       Q2E_VCFG_SCANL_SHIFT     = 3;
localparam [7:0] Q2E_VMODE_OFF            = 8'h00;   // sharp colour, green text
localparam [7:0] Q2E_VMODE_COLOR_TV       = 8'h01;
localparam [7:0] Q2E_VMODE_GREEN          = 8'h02;
localparam [7:0] Q2E_VMODE_AMBER          = 8'h03;
localparam [7:0] Q2E_VMODE_WHITE          = 8'h04;   // 5..7 decode as Off

// Disk II Upload Flags (Command 0x30, Byte 6)
localparam [7:0] Q2E_DSK_UP_FLAG_LAST     = 8'h01;
localparam [7:0] Q2E_DSK_UP_FLAG_RO       = 8'h02;
localparam [7:0] Q2E_DSK_UP_FLAG_BAD      = 8'h04;

// ProDOS HD Stream Flags (Command 0x38, Byte 6)
localparam [7:0] Q2E_HD_FLAG_LAST         = 8'h01;
localparam [7:0] Q2E_HD_FLAG_ERR          = 8'h02;
localparam [7:0] Q2E_HD_FLAG_FB           = 8'h04;  // the chunk is splash framebuffer words: word {blk, word_off}

// DDR3 Read Flags (Command 0x39, Byte 1)
localparam [7:0] Q2E_DDR_RD_DRIVE         = 8'h01;
localparam [7:0] Q2E_DDR_RD_FLOPPY        = 8'h02;
localparam [7:0] Q2E_DDR_RD_CLEAR_DIRTY   = 8'h04;
localparam [7:0] Q2E_DDR_RD_DIRTY_MAP     = 8'h08;  // read & clear 16 words (256 blocks) of floppy dirty bitmap

// Telemetry Byte 7 (Q2E_TEL_OFF_FL_WR_BLK_HI) capability & status bits
localparam [7:0] Q2E_TEL_FL_DIRTY_MAP     = 8'h20;  // 1: FPGA has Q2E_DDR_RD_DIRTY_MAP
localparam [7:0] Q2E_TEL_FLHI_CHUNK_BUSY  = 8'h10;  // 1: WOZ (0x30) or HD (0x38) chunk buffer still draining to DDR3

// Debugger run control (Documents/Designs/debugger_design.md 5.1, 5.2).  One
// contiguous opcode block; payload bytes are numbered from 1 in the frames.
// The telemetry side rides the capture window (bytes 16..47) behind a mode
// bit, the same way Q2E_CMD_DDR_READ re-points that window at its readback
// buffer: the 64-byte frame is fully allocated, so no new frame offsets
// exist -- byte values below are indices INTO the debug-mode window.
// Debugger commands ($50-$58).  Every DBG command carries at least one
// payload byte (ignored where unused): the dispatcher strokes the FSM when
// the command's last payload byte lands.
localparam [7:0] Q2E_CMD_DBG_HALT         = 8'h50;  // halt at the next fetch
localparam [7:0] Q2E_CMD_DBG_CONT         = 8'h51;  // resume (trampoline-aware)
localparam [7:0] Q2E_CMD_DBG_STEP         = 8'h52;  // b1: 0 = instruction, 1 = cycle
localparam [7:0] Q2E_CMD_DBG_BP_SET       = 8'h53;  // b1 slot, b2/b3 addr lo/hi,
                                                    // b4 {bit1 sync_only, bit0 rwb(read=1)}
localparam [7:0] Q2E_CMD_DBG_BP_CLR       = 8'h54;  // b1 slot (0xFF = all)
localparam [7:0] Q2E_CMD_DBG_PEEK         = 8'h55;  // b1/b2 addr lo/hi, b3 bank, b4 len 1..16
localparam [7:0] Q2E_CMD_DBG_POKE         = 8'h56;  // b1/b2 addr lo/hi, b3 bank, b4 len 1..8,
                                                    // b5..b12 data (always 8 bytes, low first)
localparam [7:0] Q2E_CMD_DBG_TRACE        = 8'h57;  // b1: bit0 arm/restart, bit1 start the drain;
                                                    // b1=0x04 stops a drain, b1=0x00 disarms
localparam [7:0] Q2E_CMD_DBG_REGS         = 8'h58;  // refresh the register state image

// DBG_POKE/DBG_PEEK bank (byte 3).  The window banks share the aux bit: the
// window/aux split is address-decided in a2_bus, the debugger's bit only
// forces aux.
localparam [7:0] Q2E_DBG_BANK_MAIN        = 8'h00;  // U11 / whatever the soft switches say
localparam [7:0] Q2E_DBG_BANK_AUX         = 8'h01;  // aux RAM forced
localparam [7:0] Q2E_DBG_BANK_WIN_MAIN    = 8'h02;  // display window, main
localparam [7:0] Q2E_DBG_BANK_WIN_AUX     = 8'h03;  // display window, aux

// Telemetry byte 13 bits 3..0 are free; bit 3 re-points the capture window
// (Q2E_TEL_OFF_CAP_DATA_START..END) at the debug stream.
localparam [7:0] Q2E_TEL_CAPF_DBG_SEL     = 8'h08;

// Debug-mode window layout: indices from Q2E_TEL_OFF_CAP_DATA_START.
localparam [5:0] Q2E_TEL_DBG_STATUS       = 6'd0;   // see Q2E_TEL_DBG_ST_*
localparam [5:0] Q2E_TEL_DBG_PC_HI        = 6'd1;   // PC at the halt (address bus)
localparam [5:0] Q2E_TEL_DBG_PC_LO        = 6'd2;
localparam [5:0] Q2E_TEL_DBG_REGS_BASE    = 6'd3;   // $01xx low byte of the image
localparam [5:0] Q2E_TEL_DBG_REGS         = 6'd4;   // first of 8 image bytes (4..11)
localparam [5:0] Q2E_TEL_DBG_PEEK         = 6'd12;  // first of up to 16 peek bytes (12..27)
localparam [5:0] Q2E_TEL_DBG_PEEK_LEN     = 6'd28;  // valid bytes at PEEK (0 = none)
localparam [5:0] Q2E_TEL_DBG_TRACE_ARM    = 6'd29;  // DBG_TRACE echo
localparam [5:0] Q2E_TEL_DBG_SEQ          = 6'd30;  // increments on every DBG command

// Trace-drain layout: while a DBG_TRACE drain is streaming, the same window
// (indices 0..31) carries the ring instead of the status/regs/peek bytes.
// 4096 entries x 5 bytes = 683 frames; frame byte 1's count says when it is
// done (0).  An entry is {a_lo, a_hi, d, flags, 0} and the flag bits are
// Q2E_TEL_DBG_TRF_*.
localparam [5:0] Q2E_TEL_DBG_TRACE_HDR    = 6'd0;   // {1'b1 streaming, trace_armed, seq[5:0]}
localparam [5:0] Q2E_TEL_DBG_TRACE_CNT    = 6'd1;   // entries in this frame (0..6; 0 = done)
localparam [5:0] Q2E_TEL_DBG_TRACE_DATA   = 6'd2;   // first entry byte (2..31)
localparam [7:0] Q2E_TEL_DBG_TRF_RWBN     = 8'h00;  // flags[7]: 0 = read cycle, 1 = write
localparam [7:0] Q2E_TEL_DBG_TRF_SYNC     = 8'h40;  // flags[6]: an opcode fetch
localparam [7:0] Q2E_TEL_DBG_TRF_HELD     = 8'h20;  // flags[5]: the cycle was DDR3-held
localparam [7:0] Q2E_TEL_DBG_TRF_CATCH    = 8'h10;  // flags[4]: the cycle the debugger caught

// Q2E_TEL_DBG_STATUS bits
localparam [7:0] Q2E_TEL_DBG_ST_PARKED    = 8'h80;  // bus master (BE low, PHI2 parked)
localparam [7:0] Q2E_TEL_DBG_ST_TRAMP     = 8'h40;  // parked in the spin; image ready
localparam [7:0] Q2E_TEL_DBG_ST_BP_HIT    = 8'h20;  // the halt came from a breakpoint
localparam [7:0] Q2E_TEL_DBG_ST_TRACE     = 8'h10;  // trace armed (ring: see design 6)
localparam [7:0] Q2E_TEL_DBG_ST_HALTED    = 8'h08;  // RDY asserted
localparam [7:0] Q2E_TEL_DBG_ST_SYNC      = 8'h04;  // SYNC pin, registered
localparam [7:0] Q2E_TEL_DBG_ST_ACTIVE    = 8'h02;  // SYNC edges seen recently
localparam [7:0] Q2E_TEL_DBG_ST_EN        = 8'h01;  // debug session armed

// The trampoline's soft switch (design 4.2): a $C040 read returns
// {bit7 go_flag, 7'b0}, decoded unconditionally.
localparam [15:0] Q2E_DBG_GO_ADDR         = 16'hC040;

// ---------------------------------------------------------------------------
// Super Serial Card (slot 1 or 2 by profile, $C0n0-$C0nF): a 6551 ACIA with
// card-side FIFOs, bridged to the Copper virtual modem (PRD 15.2, FR4.1/FR4.2).
// The 341-0065 card ROM is staged by Copper (Q2E_ROM_ID_SSC).
// ---------------------------------------------------------------------------
localparam [7:0] Q2E_CMD_SSC_TX           = 8'h60;  // b1 count 1..28, b2..b29 bytes into the card's RX FIFO
localparam [7:0] Q2E_CMD_SSC_RX           = 8'h61;  // answer in the window: count,status,cmd,ctrl,data
localparam [7:0] Q2E_CMD_SSC_LINE         = 8'h62;  // b1 = modem status lines {.., DSR, DCD}
localparam [7:0] Q2E_CMD_PRN_READ         = 8'h65;  // answer in the window: b0 count (0..28), b1..b28 printer data
localparam [4:0] Q2E_PRN_WIN_DATA_MAX     = 5'd28;
localparam [7:0] Q2E_TEL_DSKF_PRN_DATA    = 8'h08;  // bit 3 in Q2E_TEL_OFF_DSK_DBG_FLAGS: printer FIFO has bytes
localparam [7:0] Q2E_TEL_DSKF_ACFG_PRESENT = 8'h04; // bit 2 in Q2E_TEL_OFF_DSK_DBG_FLAGS: FPGA supports 0x48
localparam [7:0] Q2E_TEL_DSKF_ACFG_MASK   = 8'h03;  // bits 1..0 in Q2E_TEL_OFF_DSK_DBG_FLAGS: {analog_audio, drive_sound}
localparam [7:0] Q2E_TEL_FLHI_HDMI_AUDIO_PRESENT = 8'h40; // bit 6 in Q2E_TEL_OFF_FL_WR_BLK_HI: FPGA supports acfg[2]
localparam [7:0] Q2E_TEL_FLHI_HDMI_AUDIO  = 8'h80;  // bit 7 in Q2E_TEL_OFF_FL_WR_BLK_HI: echoes acfg[2]
localparam [7:0] Q2E_ACFG_DRIVE_SOUND     = 8'h01;
localparam [7:0] Q2E_ACFG_ANALOG_AUDIO    = 8'h02;
localparam [7:0] Q2E_ACFG_HDMI_AUDIO      = 8'h04;
localparam [7:0] Q2E_ACFG_MASK            = 8'h07;
localparam [7:0] Q2E_ACFG_DEFAULT         = 8'h07;

// 0x61 readback, indices from Q2E_TEL_OFF_CAP_DATA_START.
localparam [5:0] Q2E_SSC_WIN_COUNT        = 6'd0;
localparam [5:0] Q2E_SSC_WIN_STATUS       = 6'd1;
localparam [5:0] Q2E_SSC_WIN_CMD          = 6'd2;
localparam [5:0] Q2E_SSC_WIN_CTRL         = 6'd3;
localparam [5:0] Q2E_SSC_WIN_DATA         = 6'd4;
localparam [5:0] Q2E_SSC_WIN_DATA_MAX     = 6'd28;

// 0x62 line bits (1 = asserted, the 6551 status polarity).
localparam [7:0] Q2E_SSC_LINE_DCD         = 8'h01;
localparam [7:0] Q2E_SSC_LINE_DSR         = 8'h02;

// Telemetry byte 13, low three bits: PRESENT, the card holds TX bytes, and
// DTR/baud changed since the last 0x61 read.
localparam [7:0] Q2E_TEL_CAPF_SSC_PRESENT = 8'h01;
localparam [7:0] Q2E_TEL_CAPF_SSC_TX      = 8'h02;
localparam [7:0] Q2E_TEL_CAPF_SSC_ATTN    = 8'h04;

// 6551 status register.
localparam [7:0] Q2E_SSC_ST_IRQ           = 8'h80;
localparam [7:0] Q2E_SSC_ST_DSR           = 8'h40;
localparam [7:0] Q2E_SSC_ST_DCD           = 8'h20;
localparam [7:0] Q2E_SSC_ST_TDRE          = 8'h10;
localparam [7:0] Q2E_SSC_ST_RDRF          = 8'h08;
localparam [7:0] Q2E_SSC_ST_OVRN          = 8'h04;
localparam [7:0] Q2E_SSC_ST_FE            = 8'h02;
localparam [7:0] Q2E_SSC_ST_PE            = 8'h01;

// 6551 command register.
localparam [7:0] Q2E_SSC_CMD_DTR          = 8'h01;  // DTR; also enables the receiver
localparam [7:0] Q2E_SSC_CMD_IRD          = 8'h02;  // 1 = receiver/line interrupt disabled
localparam [7:0] Q2E_SSC_CMD_TIC          = 8'h0C;  // transmitter control: 01 = TX interrupt on, else RTS/break
localparam [7:0] Q2E_SSC_CMD_ECHO         = 8'h10;

