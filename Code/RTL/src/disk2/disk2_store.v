// Disk ][ image store: the two drives' WOZ files in DDR3, played a bit at a time.
//
// Each drive's .woz (Copper uploads the whole file, up to 1 MB, SPI cmd 0x30)
// sits in DDR3 region 1 byte for byte: file byte n of drive d is half of
// word {d, n[19:1]}, the low half for an even n.  Nothing here knows what a
// sector is.  The card (src/disk2/disk2_card.v) says which drive and which
// quarter track the head is on, and once per bit cell takes the bit under the
// head and moves on, writing one in its place in write mode.  This module
// finds that quarter track's bits through the file's own tables (WOZ 2
// reference, applesaucefdc.com/woz/reference2):
//
//   TMAP  byte 88 + quarter track: the TRKS index, 0xFF = no track there
//   TRKS  bytes 256 + 8 i: starting block (u16), block count, bit count (u32)
//   bits  from that block (512 bytes each), MSB first, wrapping at the count
//
// and keeps the 16-bit word under the head in hand with the next one fetched
// behind it, so a bit is always there: a word is 16 bit cells, ~1,750 clocks,
// against a DDR3 read of a few tens.  A written word goes back when the head
// leaves it (or write mode ends), and fl_wr says so.  Copper reads the file back
// through the rb_* port and saves what changed (PRD 10.1).  An empty quarter track,
// a track not fetched yet, or no disk gives rd_ok = 0, and the card makes the
// MC3470's noise from that.
`default_nettype none

module disk2_store (
    input  wire        clk,           // clk_bus
    input  wire        reset,

    // The head, from the card
    input  wire        drive,         // 0 = drive 1
    input  wire [7:0]  qtr,           // quarter track, 0..159
    input  wire        bit_tick,      // the bit cell ends: move on one bit
    input  wire        wr_en,         // Q7: ...having written wr_bit in it; the word goes back when it drops
    input  wire        wr_bit,
    output wire        rd_bit,        // the bit under the head
    output wire        rd_ok,         // ...is a real one
    output wire [1:0]  drv_present,   // a drive holds an image
    output wire [1:0]  drv_writable,  // ...and it is not write protected

    // A written word went to DDR3: the file block it belongs to (one-clock pulse)
    output reg         fl_wr = 1'b0,
    output reg         fl_wr_drv = 1'b0,
    output reg  [10:0] fl_wr_blk = 11'd0,

    // The bulk port Copper loads a file through, a byte at a time; addresses are
    // byte offsets in the file
    input  wire        up_go,
    input  wire        up_drive,
    input  wire [19:0] up_addr,
    input  wire [7:0]  up_data,
    input  wire        up_last,       // the file's last byte: the drive holds it now
    input  wire        up_ro,         // ...write protected (INFO byte 22)
    input  wire        up_bad,        // eject the drive
    output wire        up_busy,
    output reg         up_done,

    // Copper reading a file back, a word at a time: last in line, as nothing
    // waits on it the way the head does
    input  wire        rb_go,
    input  wire        rb_drive,
    input  wire [18:0] rb_word,
    output reg         rb_done = 1'b0,
    output reg  [15:0] rb_data = 16'd0,

    // DDR3 port to the arbiter (src/ddr3_port.v), region 1
    output reg         dsk_go,
    output reg  [21:0] dsk_addr,
    output reg         dsk_we,
    output reg  [15:0] dsk_wdata,
    input  wire [15:0] dsk_rdata,
    input  wire        dsk_ack,
    output wire [3:0]  dbg_status,
    output wire [7:0]  dbg_tidx
);

    reg [1:0] present = 2'b00, writable = 2'b00;
    reg [1:0] is_woz1 = 2'b00;
    assign drv_present  = present;
    assign drv_writable = present & writable;

    // the DDR3 word of a drive's word index
    function [21:0] waddr(input d, input [18:0] w);
        waddr = {2'b00, d, w};
    endfunction

    // ------------------------------------------------------------------
    // Where the head is: the track the lookup found
    // ------------------------------------------------------------------
    reg        lk_drv = 1'b0;          // what it was found for
    reg [7:0]  lk_q   = 8'hFF;
    reg        lk_ok  = 1'b0;          // the lookup is done (and still the head's)
    reg        tv     = 1'b0;          // ...and there is a track
    reg [18:0] t_base = 19'd0;         // its first word
    reg [19:0] t_bits = 20'd0;         // its length in bits
    reg [7:0]  t_idx  = 8'd0;          // TRKS index, during the lookup
    reg [1:0]  lk_st  = 2'd0;          // 0 TMAP, 2 bits lo, 3 bits hi, 1 start
    reg        lk_moved = 1'b0;        // a clock late, which a head step cannot notice
    reg        lk_wait  = 1'b0;        // woz1_track_word is taking the new t_idx
    always @(posedge clk) lk_moved <= lk_drv != drive || lk_q != qtr;
    wire       lk_want = !lk_ok || lk_moved;

    // The bit position, and the word under the head with the next behind it
    reg [19:0] pos  = 20'd0;
    reg [15:0] buf0 = 16'd0, buf1 = 16'd0;
    reg [15:0] w0   = 16'd0, w1   = 16'd0;   // their word indices in the track
    reg        ok0  = 1'b0,  ok1  = 1'b0, dirty0 = 1'b0;
    wire [3:0] bi   = {pos[3], ~pos[2:0]};    // MSB first; the even byte is the low half
    assign rd_ok  = tv && lk_ok && !lk_want && ok0;
    assign rd_bit = buf0[bi];

    // The write-back RMW consumes the bit index one tick late (registered),
    // so the 16-bit barrel shift hangs off a flop instead of pos's decode --
    // the audit's clk_bus path 10 (pos -> buf0).  pos only moves on bit_tick,
    // so between ticks bi_q equals bi and the written word is unchanged;
    // rd_bit stays on the live bi for unchanged read timing.
    reg [3:0] bi_q = 4'd0;
    always @(posedge clk) bi_q <= bi;

    reg [19:0] pos_inc_reg = 20'd0;
    reg [15:0] w0_inc_reg  = 16'd0;

    reg [19:0] pos_next = 20'd0;
    reg        word_diff = 1'b0;
    reg        w1_match = 1'b0;
    reg [15:0] w0_next = 16'd0;

    always @(posedge clk) begin
        if (!bit_tick) begin
            pos_inc_reg <= pos + 20'd1;
            w0_inc_reg  <= w0 + 16'd1;

            pos_next    <= (pos_inc_reg >= t_bits) ? 20'd0 : pos_inc_reg;
            word_diff   <= (pos[3:0] == 4'hF) || (pos_inc_reg >= t_bits);
            w1_match    <= ok1;
            w0_next     <= ({w0_inc_reg, 4'd0} >= t_bits) ? 16'd0 : w0_inc_reg;
        end
    end

    wire        wr_now  = bit_tick && wr_en && rd_ok && writable[lk_drv];
    wire [15:0] buf0_wr = wr_now ? (buf0 & ~(16'd1 << bi_q)) | ({15'd0, wr_bit} << bi_q) : buf0;

    // A word on its way back to DDR3
    reg        wb_pend = 1'b0;
    reg [21:0] wb_addr = 22'd0;
    reg [15:0] wb_data = 16'd0;
    wire [18:0] w0_word = t_base + {3'd0, w0};

    // ------------------------------------------------------------------
    // The DDR3 engine: one word at a time
    // ------------------------------------------------------------------
    localparam [2:0] K_WB = 3'd0, K_UP = 3'd1, K_RB = 3'd2, K_LK = 3'd3, K_F0 = 3'd4, K_F1 = 3'd5;
    reg        busy_q = 1'b0;
    reg [2:0]  kind   = K_WB;
    reg [15:0] f_w    = 16'd0;           // the word a fetch is for
    reg [7:0]  up_hold = 8'd0;
    reg        up_have = 1'b0;
    assign     up_busy = busy_q || up_done;
    assign     dbg_status = {tv, lk_ok, ok0, busy_q};
    assign     dbg_tidx   = t_idx;

    // the lookup's word: TMAP byte 88 + q is word 44 + q/2;
    // WOZ2: TRKS entry i is words 128 + 4i ..
    // WOZ1: track i is words 128 + 3328*i, bit count at word + 3324
    // Hardware DSP multiplier (3328 words = 6656 bytes per track; t_idx is 0..79,
    // fitting in 7 bits; 7x12 bit product maps cleanly to a single 18x18 DSP
    // block).  The attribute pins that mapping: clk_bus has 0.4 % of margin and
    // its fabric carry chains sit next to the DDR3 shadow (see mockingboard.v),
    // so this must not fall back to LUT logic on a future tweak.
    (* syn_dspstyle = "dsp" *) wire [18:0] woz1_track_word_x = t_idx[6:0] * 12'd3328;
    reg  [18:0] woz1_track_word = 19'd128;
    always @(posedge clk) woz1_track_word <= 19'd128 + woz1_track_word_x;
    wire [18:0] lk_word = (lk_st == 2'd0) ? 19'd44 + {12'd0, qtr[7:1]} :
                          is_woz1[lk_drv] ? (woz1_track_word + 19'd3324) :
                          19'd128 + {9'd0, t_idx, 2'b00} + {17'd0, lk_st == 2'd1 ? 2'd0 : lk_st};

    reg        pos_clamp = 1'b0;
    reg [1:0]  f1_hold   = 2'd0;       // wait 2 !bit_tick cycles for w0_next pipeline after w0 updates

    always @(posedge clk) begin
        dsk_go    <= 1'b0;
        fl_wr     <= 1'b0;
        pos_clamp <= 1'b0;
        if (!up_go)   up_done    <= 1'b0;
        if (!rb_go)   rb_done    <= 1'b0;
        lk_wait <= 1'b0;
        if (f1_hold != 2'd0 && !bit_tick) f1_hold <= f1_hold - 2'd1;
        if (pos_clamp && pos >= t_bits) pos <= 20'd0;

        // ---- the head ----
        if (bit_tick && rd_ok) begin
            pos <= pos_next;
            if (word_diff) begin
                // leaving the word: send it back if it was written
                if (dirty0 || wr_now) begin
                    wb_pend <= 1'b1; wb_addr <= waddr(lk_drv, w0_word); wb_data <= buf0_wr;
                    fl_wr <= 1'b1; fl_wr_drv <= lk_drv; fl_wr_blk <= w0_word[18:8];
                end
                dirty0 <= 1'b0;
                if (w1_match) begin buf0 <= buf1; w0 <= w1; ok1 <= 1'b0; f1_hold <= 2'd2; end
                else ok0 <= 1'b0;
            end else begin
                buf0 <= buf0_wr;
                if (wr_now) dirty0 <= 1'b1;
            end
        end else if (dirty0 && (!wr_en || lk_want) && !wb_pend) begin
            // write mode is over (or the head is moving): the word goes back now
            wb_pend <= 1'b1; wb_addr <= waddr(lk_drv, w0_word); wb_data <= buf0;
            fl_wr <= 1'b1; fl_wr_drv <= lk_drv; fl_wr_blk <= w0_word[18:8];
            dirty0 <= 1'b0;
        end

        // a new head position (or a disk in or out) looks the track up again
        if (lk_want && lk_ok && !dirty0) begin
            lk_ok <= 1'b0; ok0 <= 1'b0; ok1 <= 1'b0; lk_st <= 2'd0;
        end

        if (up_bad) begin present[up_drive] <= 1'b0; is_woz1[up_drive] <= 1'b0; up_have <= 1'b0; lk_ok <= 1'b0; lk_st <= 2'd0; ok0 <= 1'b0; ok1 <= 1'b0; end

        if (!busy_q) begin
            if (wb_pend) begin
                busy_q <= 1'b1; kind <= K_WB; dsk_go <= 1'b1; dsk_we <= 1'b1;
                dsk_addr <= wb_addr; dsk_wdata <= wb_data;
                wb_pend <= 1'b0;
            end else if (up_go && !up_done) begin
                // a byte of a file being loaded: two make a word
                up_done <= 1'b1;
                if (up_addr == 20'd0) begin
                    // Start of a new image: mark drive absent while streaming and drop any stale odd byte
                    present[up_drive] <= 1'b0;
                    if (up_drive == lk_drv) begin lk_ok <= 1'b0; lk_st <= 2'd0; ok0 <= 1'b0; ok1 <= 1'b0; end
                end
                if (up_addr == 20'd3) is_woz1[up_drive] <= (up_data == "1");
                if (up_last) begin
                    present[up_drive] <= 1'b1; writable[up_drive] <= !up_ro;
                    if (up_drive == lk_drv) begin lk_ok <= 1'b0; lk_st <= 2'd0; ok0 <= 1'b0; ok1 <= 1'b0; end
                end
                if (up_have && up_addr != 20'd0) begin
                    busy_q <= 1'b1; kind <= K_UP; dsk_go <= 1'b1; dsk_we <= 1'b1;
                    dsk_addr  <= waddr(up_drive, up_addr[19:1]);
                    dsk_wdata <= up_addr[0] ? {up_data, up_hold} : {up_hold, up_data};
                    up_have   <= 1'b0;
                end else if (up_last) begin
                    // Odd-length file: flush final byte in the low half of the word
                    busy_q <= 1'b1; kind <= K_UP; dsk_go <= 1'b1; dsk_we <= 1'b1;
                    dsk_addr  <= waddr(up_drive, up_addr[19:1]);
                    dsk_wdata <= {8'h00, up_data};
                    up_have   <= 1'b0;
                end else begin
                    up_hold <= up_data; up_have <= 1'b1;
                end
            end else if (!lk_ok && !dirty0 && present[drive] && !lk_wait) begin
                if (lk_want && (lk_drv != drive || lk_q != qtr)) begin
                    // latch what this lookup is for; a move mid-lookup restarts it
                    lk_drv <= drive; lk_q <= qtr; lk_st <= 2'd0;
                end else begin
                    busy_q <= 1'b1; kind <= K_LK; dsk_go <= 1'b1; dsk_we <= 1'b0;
                    dsk_addr <= waddr(lk_drv, lk_word);
                end
            end else if (!lk_ok && !present[drive] && !lk_wait) begin
                // no disk: no track
                lk_drv <= drive; lk_q <= qtr; lk_ok <= 1'b1; tv <= 1'b0;
            end else if (lk_ok && tv && !ok0 && !pos_clamp) begin
                busy_q <= 1'b1; kind <= K_F0; dsk_go <= 1'b1; dsk_we <= 1'b0;
                f_w <= pos[19:4];
                dsk_addr <= waddr(lk_drv, t_base + {3'd0, pos[19:4]});
            end else if (lk_ok && tv && ok0 && !ok1 && (f1_hold == 2'd0)) begin
                busy_q <= 1'b1; kind <= K_F1; dsk_go <= 1'b1; dsk_we <= 1'b0;
                f_w <= w0_next;
                dsk_addr <= waddr(lk_drv, t_base + {3'd0, w0_next});
            end else if (rb_go && !rb_done) begin
                busy_q <= 1'b1; kind <= K_RB; dsk_go <= 1'b1; dsk_we <= 1'b0;
                dsk_addr <= waddr(rb_drive, rb_word);
            end
        end else if (dsk_ack) begin
            busy_q <= 1'b0;
            case (kind)
                K_WB:   ; // wb_pend already cleared on issue (1-deep pipeline)
                K_RB:   begin rb_data <= dsk_rdata; rb_done <= 1'b1; end
                K_LK: if (lk_drv == drive && lk_q == qtr) begin lk_wait <= 1'b1; case (lk_st)
                    2'd0: begin
                        t_idx <= qtr[0] ? dsk_rdata[15:8] : dsk_rdata[7:0];
                        if ((qtr[0] ? dsk_rdata[15:8] : dsk_rdata[7:0]) >= (is_woz1[lk_drv] ? 8'd80 : 8'd160)) begin
                            tv <= 1'b0; lk_ok <= 1'b1;            // 0xFF: no track here
                        end else lk_st <= is_woz1[lk_drv] ? 2'd1 : 2'd2;
                    end
                    2'd2: begin t_bits[15:0] <= dsk_rdata; lk_st <= 2'd3; end
                    2'd3: begin t_bits[19:16] <= dsk_rdata[3:0]; lk_st <= 2'd1;
                                if (dsk_rdata[15:4] != 12'd0) begin tv <= 1'b0; lk_ok <= 1'b1; end end
                    default: begin                                // state 1: start block (WOZ2) or bit count (WOZ1)
                        if (is_woz1[lk_drv]) begin
                            t_bits    <= {4'd0, dsk_rdata};
                            t_base    <= woz1_track_word;
                            tv        <= (dsk_rdata != 16'd0);
                            lk_ok     <= 1'b1;
                            pos_clamp <= 1'b1;
                        end else begin
                            t_base    <= {dsk_rdata[10:0], 8'd0};
                            tv        <= t_bits != 20'd0 && dsk_rdata[15:11] == 5'd0;
                            lk_ok     <= 1'b1;
                            pos_clamp <= 1'b1;                        // a shorter track
                        end
                    end
                endcase end
                // a fetch the head has moved away from (lk_ok or ok0 cleared) is dropped
                K_F0: if (lk_ok && f_w == pos[19:4]) begin
                    buf0 <= dsk_rdata; w0 <= f_w; ok0 <= 1'b1; ok1 <= 1'b0; f1_hold <= 2'd2;
                end
                K_F1: if (lk_ok && ok0 && f_w == w0_next) begin
                    buf1 <= dsk_rdata; w1 <= f_w; ok1 <= 1'b1;
                end
                default: ;   // K_UP
            endcase
        end

        if (reset) begin
            busy_q <= 1'b0; wb_pend <= 1'b0; up_have <= 1'b0; f1_hold <= 2'd0;
            lk_ok <= 1'b0; ok0 <= 1'b0; ok1 <= 1'b0; dirty0 <= 1'b0; pos <= 20'd0;
            // a reset does not take the disks out: the files are in DDR3
        end
    end

endmodule

`default_nettype wire
