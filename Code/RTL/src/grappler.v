// ============================================================================
// grappler.v - Orange Micro Grappler+ Parallel Printer Interface
// Part of Project Quercetin //e 20K (Q2e)
//
// Emulates the Orange Micro Grappler+ parallel printer interface card:
//   - Centronics parallel data output latch and auto-handshaking
//   - Authentic 4 KB Grappler+ ROM v3.2 ($Cs00 slot page + $C800 expansion ROM)
//   - Dual-bank ROM switching ($C0s1 sets upper 2KB bank; $Cs00 resets to lower)
//   - Hardware polling loop mapping ($CsC0-$CsFF -> $Cs80-$CsBF when !ack_latch)
//   - Control / status register ($C0s0) with printer status bits and DIP switches
//   - Interrupt enable/disable controls
//   - Dynamic ROM staging port for Copper (Q2E_ROM_ID_GRAPPLER)
// ============================================================================

`default_nettype none

module grappler #(
    parameter [3:0] SLOT = 4'd1
) (
    input  wire        clk,
    input  wire        rst,

    // ---- 6502 Bus Interface ------------------------------------------------
    input  wire [7:0]  a,            // A[7:0] of cycle
    input  wire [15:0] a_full,       // Full address for $C800-$CFFF and slot ROM
    input  wire        sel_io,       // Active for $C0s0 - $C0sF
    input  wire        sel_rom,      // Active for $Cs00 - $CsFF
    input  wire        sel_c8,       // Active for $C800 - $CFFF when this slot owns it
    input  wire        rd_q,         // 1 = read, 0 = write
    input  wire        io_last,      // High on last clock of cycle (strobe)
    input  wire [7:0]  din,          // Data from CPU
    output wire [7:0]  dout,         // Data to CPU
    output wire        dout_oe,      // Drive bus enable
    output wire        irq,          // Active-high interrupt to slot_irq

    // ---- Printer Data Output (Centronics / Virtual Printer) ----------------
    output reg  [7:0]  prn_data = 8'h00,
    output reg         prn_strobe = 1'b0,
    input  wire        prn_busy,

    // ---- Copper Printer FIFO & Readback Window -----------------------------
    output wire        prn_has_data,
    input  wire        prn_win_load,
    input  wire [4:0]  prn_win_idx,
    output wire [7:0]  prn_win_data,
    output wire [4:0]  prn_win_count,

    // ---- Dynamic ROM Staging Port ------------------------------------------
    input  wire        stage_we,
    input  wire [11:0] stage_addr,
    input  wire [7:0]  stage_data
);

    // =========================================================================
    // 1. 4 KB Banked Firmware ROM (Grappler+ v3.2)
    // =========================================================================
    reg [7:0] card_rom [0:4095];
`ifdef Q2E_SIM_ROMS   // ROMs are staged by Copper at boot; only the simulator preloads them
    initial $readmemh("roms/grappler_rom.hex", card_rom);
`endif

    reg rom_bank = 1'b0;  // 0 = lower 2KB (offset $000..$7FF), 1 = upper 2KB (offset $800..$FFF)

    // Addressing inside 4KB ROM:
    // Slot ROM ($Cs00-$CsFF):
    //   Lower 256 bytes of lower 2KB bank.
    //   If !ack_latch and a[7]==1 ($Cs80-$CsFF): bit 6 is masked to 0 ($Cs80-$CsBF),
    //   which redirects execution to the polling loop.
    wire is_c8 = (a_full[15:11] == 5'b11001);
    wire [7:0] slot_offset = (!ack_latch && a_full[7]) ? (a_full[7:0] & 8'hBF) : a_full[7:0];
    wire [11:0] rom_addr = is_c8 ? {rom_bank, a_full[10:0]} : {4'h0, slot_offset};

    reg [7:0] rom_dout = 8'h00;
    always @(posedge clk) begin
        if (stage_we) card_rom[stage_addr] <= stage_data;
        rom_dout <= card_rom[rom_addr];
    end

    // =========================================================================
    // 2. Control, Status & Handshaking Registers ($C0s0 - $C0sF)
    // =========================================================================
    reg [7:0] data_latch  = 8'hFF;
    reg       ack_latch   = 1'b1;   // 1 = acknowledged / ready, 0 = busy
    reg       irq_disable = 1'b1;   // 1 = IRQ disabled, 0 = IRQ enabled
    reg       irq_flag    = 1'b0;
    reg [3:0] ack_timer   = 4'd0;   // auto-ack pulse generator

    // =========================================================================
    // 3. Printer FIFO & Copper Window Readback
    // =========================================================================
    reg [7:0] prn_fifo [0:255];
    reg [8:0] prn_wp = 9'd0;
    reg [8:0] prn_rp = 9'd0;
    wire prn_fifo_empty = (prn_wp == prn_rp);
    wire [8:0] prn_fifo_count = prn_wp - prn_rp;
    reg  prn_has_data_q = 1'b0;
    always @(posedge clk) prn_has_data_q <= !prn_fifo_empty;
    assign prn_has_data = prn_has_data_q;
    wire internal_busy = (prn_fifo_count >= 9'd240);

    reg        win_busy = 1'b0;
    reg [4:0]  win_i    = 5'd0;
    reg [4:0]  win_n    = 5'd0;
    reg [7:0]  win_buf [0:27];
    assign prn_win_data  = win_buf[prn_win_idx];
    assign prn_win_count = win_n;
    wire [7:0] prn_head = prn_fifo[prn_rp[7:0]];

    // Status byte read from $C0s0:
    //   Bit 7: IRQ flag
    //   Bits 6..4: DIP switches (3'b000 = Epson series)
    //   Bit 3: Busy (0 = ready, 1 = busy)
    //   Bit 2: Paper Empty (0 = paper present)
    //   Bit 1: Select (1 = printer online)
    //   Bit 0: ACK latch (1 = ready / acked, 0 = waiting)
    wire [7:0] status_byte = {irq_flag, 3'b000, (prn_busy | internal_busy), 1'b0, 1'b1, ack_latch};

    assign dout = sel_io ? status_byte : rom_dout;
    assign dout_oe = sel_io || sel_rom || sel_c8;
    assign irq = irq_flag;

    always @(posedge clk) begin
        if (rst) begin
            rom_bank     <= 1'b0;
            data_latch   <= 8'hFF;
            ack_latch    <= 1'b1;
            irq_disable  <= 1'b1;
            irq_flag     <= 1'b0;
            ack_timer    <= 4'd0;
            prn_strobe   <= 1'b0;
            prn_data     <= 8'h00;
            prn_wp       <= 9'd0;
            prn_rp       <= 9'd0;
            win_busy     <= 1'b0;
            win_i        <= 5'd0;
            win_n        <= 5'd0;
        end else begin
            prn_strobe <= 1'b0;

            // Copper readback window copy
            if (prn_win_load) begin
                win_busy <= 1'b1;
                win_i    <= 5'd0;
                win_n    <= 5'd0;
            end else if (win_busy) begin
                if (!prn_fifo_empty) begin
                    win_buf[win_i] <= prn_head;
                    prn_rp <= prn_rp + 9'd1;
                    win_n  <= win_n + 5'd1;
                    if (win_i == 5'd27) win_busy <= 1'b0;
                    else                win_i    <= win_i + 5'd1;
                end else begin
                    win_busy <= 1'b0;
                end
            end

            // Auto-acknowledge timer: after data is latched, hold ack_latch low, then pulse high
            if (ack_timer != 4'd0) begin
                ack_timer <= ack_timer - 4'd1;
                if (ack_timer == 4'd1) begin
                    ack_latch <= 1'b1;
                    if (!irq_disable) irq_flag <= 1'b1;
                end
            end

            // Access to $Cs00 resets ROM bank to lower 2KB
            if (sel_rom && io_last) begin
                rom_bank <= 1'b0;
            end

            // Slot I/O operations
            if (sel_io && io_last) begin
                // Accessing $C0s1 sets ROM bank to upper 2KB
                if (a[0]) begin
                    rom_bank <= 1'b1;
                end

                if (!rd_q) begin
                    // Write with !A2 && !A1 && !A0 ($C0s0): latch data to printer
                    if (!a[2] && !a[1] && !a[0]) begin
                        data_latch <= din;
                        prn_data   <= din;
                        prn_strobe <= 1'b1;
                        ack_latch  <= 1'b0;
                        ack_timer  <= 4'd8;  // start auto-ack
                        if (prn_fifo_count < 9'd255) begin
                            prn_fifo[prn_wp[7:0]] <= din;
                            prn_wp <= prn_wp + 9'd1;
                        end
                    end

                    // Write with A1 ($C0s2, $C0s6, $C0sA, $C0sE): disable IRQ
                    if (a[1]) begin
                        irq_disable <= 1'b1;
                        irq_flag    <= 1'b0;
                    end

                    // Write with A2 ($C0s4, $C0s5, $C0sC, $C0sD): enable IRQ
                    if (a[2]) begin
                        irq_disable <= 1'b0;
                        if (ack_latch) irq_flag <= 1'b1;
                    end
                end
            end
        end
    end

endmodule
`default_nettype wire
