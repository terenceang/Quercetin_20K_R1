// ============================================================================
// nsc_clock.v - Dallas DS1216 / DS1315 "SmartWatch" No-Slot Clock (NSC)
// Part of Project Quercetin //e 20K (Q2e)
// Single Source of Truth: Documents/PRD/08-fpga-rtc.md & Documents/PRD/12-spi-link.md
// ============================================================================

`default_nettype none

module nsc_clock (
    input  wire        clk,            // clk_bus (~114.545 MHz)
    input  wire        bus_cycle_end,  // pulse at end of CPU memory cycle (high_last)
    input  wire [15:0] a,              // CPU address
    input  wire        rom_read,       // 1 if this cycle is a read hitting motherboard ROM
    input  wire        rtc_sync_stb,   // SPI sync pulse from ESP32 Copper
    input  wire [63:0] rtc_sync_data,  // 64-bit BCD: {year, mon, day, dow, hr, min, sec, hsec}
    input  wire [7:0]  rtc_sync_ack,   // the last rtc_wr_seq Copper has taken in
    input  wire        card_set_stb,   // a clock card (slot-2 Thunderclock) set the time
    input  wire [63:0] card_set_data,
    output reg  [7:0]  rtc_wr_seq = 8'd0, // counts times the //e set the clock
    output wire        nsc_active,     // 1 during the 64 cycles after the knock
    output wire        nsc_data_bit,   // D0 for an A2-high cycle while nsc_active
    output wire [63:0] rtc_bcd         // {year, month, day, dow, hours, minutes,
                                       // seconds, hundredths}, the time a //e set
);

    // ------------------------------------------------------------------------
    // 64-Bit Recognition Knock Pattern
    // 0xC5, 0x3A, 0xA3, 0x5C repeated twice, transmitted LSB first:
    //   Byte 0: 0xC5 (1 0 1 0 0 0 1 1)
    //   Byte 1: 0x3A (0 1 0 1 1 1 0 0)
    //   Byte 2: 0xA3 (1 1 0 0 0 1 0 1)
    //   Byte 3: 0x5C (0 0 1 1 1 0 1 0)
    //   Bytes 4-7 repeat Bytes 0-3
    // ------------------------------------------------------------------------
    localparam [63:0] PATTERN = 64'h5CA33AC55CA33AC5;

    reg [5:0]  match_cnt  = 6'd0;
    reg        mismatched = 1'b0;
    reg        wrote      = 1'b0;
    reg        streaming  = 1'b0;
    reg [5:0]  stream_cnt = 6'd0;
    reg [63:0] time_hold  = 64'd0;

    assign nsc_active   = streaming;
    assign nsc_data_bit = streaming ? time_hold[stream_cnt] : 1'b0;

    // ------------------------------------------------------------------------
    // The time: a copy of Copper's virtual clock, sent every second (PRD 8.5).
    // This is not a clock.  It has no calendar and no default date, and no reset
    // touches it, so if Copper stops the time stops, and with nothing sent yet it
    // reads zeros.  It is here because the CPU reads the first bit one cycle after
    // the knock, too soon to ask Copper.
    //
    // Only the hundredths count here, between sends, holding at 99 for the few
    // milliseconds before the next send names the next second.
    //
    // When the //e sets the time, the copy takes it at once and rtc_wr_seq counts
    // it, which is Copper's cue to read it from telemetry.  Until Copper has taken
    // it in, its sends are older than this and are dropped: each carries the last
    // rtc_wr_seq Copper saw.
    // ------------------------------------------------------------------------
    reg [63:0] rtc_time  = 64'd0;
    reg [20:0] prescaler = 21'd0;
    reg        tick_100hz = 1'b0;  // registered: a compare of the 21-bit prescaler is slow

    assign rtc_bcd = rtc_time;

    // The last bit of a transfer, written or kept, then the whole time if any was written.
    // rom_read is registered: it is stable for the whole CPU cycle, so one clock
    // of delay does not move it off the cycle, and it takes a_q's decode out of
    // the ddr_q -> hold -> high_last -> rom_cycle -> time_hold CE path, which
    // was the developer image's limiter at 0.06 % of a cycle.
    reg         rom_read_q  = 1'b0;
    always @(posedge clk) rom_read_q <= rom_read;
    wire        rom_cycle   = bus_cycle_end && rom_read_q;
    wire        stream_last = rom_cycle && streaming && (stream_cnt == 6'd63);
    wire        nsc_commit  = stream_last && (wrote || !a[2]);
    wire [63:0] hold_last   = {a[2] ? time_hold[63] : a[0], time_hold[62:0]};

    // The 64-bit time write is one tick behind the cycle-end decision.  The
    // combinational bus_cycle_end/rom_read -> rtc_time path was the clk_bus
    // long pole (DDR3 hold on the NSC); a time set is not cycle-critical.
    reg         nsc_commit_q = 1'b0;
    reg  [63:0] hold_last_q  = 64'd0;
    always @(posedge clk) begin
        nsc_commit_q <= nsc_commit;
        if (nsc_commit) hold_last_q <= hold_last;
    end

    always @(posedge clk) begin
        tick_100hz <= (prescaler == 21'd1145453) && !rtc_sync_stb;
        if (nsc_commit_q || card_set_stb) begin
            rtc_time   <= nsc_commit_q ? hold_last_q : card_set_data;
            rtc_wr_seq <= rtc_wr_seq + 8'd1;
            prescaler  <= 21'd0;
        end else if (rtc_sync_stb && rtc_sync_ack == rtc_wr_seq) begin
            rtc_time  <= rtc_sync_data;
            prescaler <= 21'd0;
        end else if (tick_100hz) begin
            prescaler <= 21'd0;
            if (rtc_time[7:0] != 8'h99)
                rtc_time[7:0] <= (rtc_time[3:0] == 4'd9) ? {rtc_time[7:4] + 4'd1, 4'd0}
                                                         : rtc_time[7:0] + 8'd1;
        end else begin
            prescaler <= prescaler + 21'd1;
        end
    end

    // ------------------------------------------------------------------------
    // Pattern Matcher & Shift Engine, as the DS1216 datasheet's ROM mode: a cycle
    // with A2 high is a read and A2 low a write, of the bit on A0.
    //   - A read during the knock aborts it and resets the pointer.
    //   - A wrong bit stops the pointer, and later writes are ignored until a read.
    //   - After the knock, the next 64 cycles of either kind shift out or in.
    // No reset: nothing in a //e takes the chip's RST pin low, and its RST bit is
    // factory set to ignore the pin anyway.  A stream left open by the RESET key
    // finishes on the next ROM reads, and the reset vector is outside its window.
    // ------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rom_cycle) begin
            if (streaming) begin
                stream_cnt <= stream_cnt + 6'd1;
                if (!a[2]) begin
                    time_hold[stream_cnt] <= a[0];
                    wrote <= 1'b1;
                end
                if (stream_cnt == 6'd63) streaming <= 1'b0;
            end else if (a[2]) begin
                match_cnt  <= 6'd0;
                mismatched <= 1'b0;
            end else if (!mismatched) begin
                if (a[0] != PATTERN[match_cnt]) begin
                    mismatched <= 1'b1;
                end else begin
                    match_cnt <= match_cnt + 6'd1;
                    if (match_cnt == 6'd63) begin
                        streaming  <= 1'b1;
                        stream_cnt <= 6'd0;
                        time_hold  <= rtc_time;
                        wrote      <= 1'b0;
                    end
                end
            end
        end
    end

endmodule

`default_nettype wire
