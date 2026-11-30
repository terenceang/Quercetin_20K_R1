// ============================================================================
// ssc.v - Super Serial Card (slot 1 or 2, by profile): 6551 ACIA + FIFOs,
//         bridged to Copper.  Addresses below are written for slot 1.
// Part of Project Quercetin //e 20K (Q2e)
//
// A real Super Serial Card is a 6551 ACIA behind a 2 KB ROM.  The ROM is
// Apple's and is not reproduced here (the same rule as the system ROMs): the
// user drops `Apple Super Serial Card ROM - 341-0065-A.bin` into
// `Machine/ROMs/Cards/` and `tools/gen_roms.py` writes `roms/ssc_rom.hex` from
// `tools/roms.csv`.  With it the card answers its slot page at $C100-$C1FF
// (ROM offset $700, where PR#1 / IN#1 jump) and the full 2 KB at $C800-$CFFF.
// The 341-0065 is what makes PR#1/IN#1 and ProDOS's slot scan work; the ACIA
// registers at $C098-$C09B work either way.
//
// Register-only still describes the parts the ROM does not cover: the 6551 is
// driven by software at $C098-$C09B (+$8 of the slot's 16 bytes), which is what
// every comms program does.  The DIP switch blocks at +$1/+$2 read 9600/SIC/P8
// 8N1, which is where the card ROM takes its baud rate and mode from.
//
// Registers (A1:A0, the 16 bytes of the slot are four registers mirrored
// every four):
//   +0  data       read = pop the receive FIFO, write = push the transmit FIFO
//   +1  status     read = status; write = programmed reset (clears overrun and
//                  command bits 4:0, keeps control and the FIFOs)
//   +2  command    parity/echo/IRQ masks/DTR/receiver enable
//   +3  control    word length and baud rate
//
// The virtual UART is not bit-clocked.  Copper paces bytes at the baud the
// control register names, so the card's FIFOs only absorb the SPI poll period:
// 256 bytes receive, 64 transmit.  Parity, framing and break cannot happen on
// a byte pipe, so those status bits stay clear (a documented deviation).
//
// Copper side (q2e_protocol.h 0x60-0x62):
//   rx_push/rx_data   one byte from the modem into the receive FIFO
//   win_load          Copper read the registers: snapshot up to 28 transmit
//                     bytes into the readback window and pop them
//   status/cmd/ctrl   live register image for that window
//   attn              command or control was written since the last 0x61
//   irq               IRQ status bit / the card's IRQB contribution
// ============================================================================

`default_nettype none

module ssc (
    input  wire        clk,
    input  wire        rst,          // RESB: what a real card's /RESET sees

    // ---- CPU bus, $C090-$C09F -------------------------------------------
    input  wire [7:0]  a,            // A[7:0] of the register cycle (registered)
    input  wire [15:0] a_full,       // the whole address, for the card ROM
    input  wire        io_read,      // one cycle strobe: a $C09x read ended
    input  wire        io_write,     // one cycle strobe: a $C09x write ended
    input  wire [7:0]  d_in,
    output wire [7:0]  d_out,
    output wire [7:0]  rom_data,     // $C100-$C1FF / $C800-$CFFF answer

    // ---- Copper byte pipe ----------------------------------------------
    input  wire        rx_push,
    input  wire [7:0]  rx_data,
    output wire        rx_full,
    output wire        tx_empty,

    input  wire        line_dcd,     // 1 = carrier (the 6551's /DCD is low)
    input  wire        line_dsr,
    input  wire        attn_ack,     // Copper completed a 0x61 read
    output reg         attn = 1'b0,
    output wire        irq,

    output wire [7:0]  status,
    output wire [7:0]  cmd,
    output wire [7:0]  ctrl,
    output wire        rx_overrun,   // sticky until a status read (test hook)

    // ---- 0x61 readback window ------------------------------------------
    input  wire        win_load,
    input  wire [4:0]  win_idx,
    output wire [7:0]  win_data,
    output wire [5:0]  win_count,

    // ---- ROM Staging Port ----------------------------------------------
    input  wire        ssc_stage_we,
    input  wire [10:0] ssc_stage_addr,
    input  wire [7:0]  ssc_stage_data
);

    // ------------------------------------------------------------ registers
    reg [7:0] cmd_reg  = 8'h00;
    reg [7:0] ctrl_reg = 8'h00;
    reg       ovrn     = 1'b0;
    reg       irq_q    = 1'b0;
    reg       dcd_q    = 1'b0, dsr_q = 1'b0;

    assign cmd         = cmd_reg;
    assign ctrl        = ctrl_reg;
    assign rx_overrun  = ovrn;
    assign irq         = irq_q;

    // ---------------------------------------------------------- receive FIFO
    // 256 bytes: two poll periods at 19200 baud are ~10 bytes, so this is
    // headroom for a stalled SPI task, not a data path.
    reg [7:0] rx_mem [0:255];
    reg [8:0] rx_wp = 9'd0, rx_rp = 9'd0;
    wire rx_empty = (rx_wp == rx_rp);
    assign rx_full = (rx_wp[8] != rx_rp[8]) && (rx_wp[7:0] == rx_rp[7:0]);
    reg  [7:0] rx_head = 8'h00;
    always @(posedge clk) rx_head <= rx_mem[rx_rp[7:0]];

    // --------------------------------------------------------- transmit FIFO
    // 64 bytes: the card-to-modem direction only has to survive one SPI poll.
    // The head is a combinational read: the 0x61 window copy pops and samples
    // it in the same cycle, so a registered copy would repeat the previous byte.
    reg [7:0] tx_mem [0:63];
    reg [6:0] tx_wp = 7'd0, tx_rp = 7'd0;
    wire tx_empty_w = (tx_wp == tx_rp);
    wire tx_full    = (tx_wp[6] != tx_rp[6]) && (tx_wp[5:0] == tx_rp[5:0]);
    assign tx_empty = tx_empty_w;
    wire [7:0] tx_head = tx_mem[tx_rp[5:0]];

    // -------------------------------------------------------------- status
    // TDRE reports room in the transmit FIFO; RDRF a byte waiting in receive.
    // FE/PE are impossible on a byte pipe and stay clear.
    assign status = {irq_q, ~line_dsr, ~line_dcd, !tx_full, !rx_empty, ovrn, 1'b0, 1'b0};

    // ---------------------------------------------------------- card ROM
    // 341-0065, supplied by the user into Machine/ROMs/Cards/ and turned into
    // roms/ssc_rom.hex by tools/gen_roms.py (tools/roms.csv is the SSOT).
    // $C100-$C1FF is the ROM's last 256 bytes (offset $700), which is the page
    // PR#1 / IN#1 jump through; $C800-$CFFF is the whole 2 KB.  The read is
    // combinational from the registered address, like d_out, so a2_bus latches
    // it on the cycle's last edge.
    reg [7:0] card_rom [0:2047];
`ifdef Q2E_SIM_ROMS   // ROMs are staged by Copper at boot; only the simulator preloads them
    initial $readmemh("roms/ssc_rom.hex", card_rom);
`endif
    wire [10:0] rom_addr = (a_full[15:11] == 5'b11001) ? {1'b0, a_full[10:0]}
                                                       : (11'h700 + {3'b000, a_full[7:0]});
    // Registered ROM output: the asynchronous 2 KB array feed to d_out was the
    // clk_bus long pole into the SoftCard read-data capture.  The CPU high
    // phase is ~500 ns, so one tick of ROM latency is invisible.
    reg  [7:0] rom_q = 8'h00;
    always @(posedge clk) begin
        if (ssc_stage_we) card_rom[ssc_stage_addr] <= ssc_stage_data;
        rom_q <= card_rom[rom_addr];
    end
    assign rom_data = rom_q;

    // ---------------------------------------------------------- address map
    // One real SSC: the 6551 sits at +$8 (the ACIA's A2 is A3 of the slot's
    // 16 bytes), so slot 1's registers are $C098-$C09B, mirrored at +$C..+$F.
    // +$1/+$2 read the two DIP switch blocks, which is where the card ROM
    // takes its baud rate and firmware mode from.  Defaults: 9600 baud,
    // SIC/P8 mode, 8N1 (DIPSW1 = $E1: S1-S4 = 1110, S6 off, S5 on).
    wire        acia    = a[3];
    wire [1:0]  reg_sel = a[1:0];
    wire [7:0]  dipsw1  = 8'hE1;
    wire [7:0]  dipsw2  = 8'h00;

    // Reads are combinational from registered state, like the clock card's:
    // a2_bus latches d_out on the same edge, and a_q has been stable since the
    // low phase ended.
    assign d_out = acia ? ((reg_sel == 2'd0) ? rx_head :
                           (reg_sel == 2'd1) ? status  :
                           (reg_sel == 2'd2) ? cmd_reg : ctrl_reg) :
                   (a[1:0] == 2'd1) ? dipsw1 :
                   (a[1:0] == 2'd2) ? dipsw2 : 8'hFF;

    // ------------------------------------------------------------ strobes
    wire rd_status = io_read  && acia && (reg_sel == 2'd1);
    wire wr_data   = io_write && acia && (reg_sel == 2'd0);
    wire wr_cmd    = io_write && acia && (reg_sel == 2'd2);
    wire wr_ctrl   = io_write && acia && (reg_sel == 2'd3);
    wire wr_reset  = io_write && acia && (reg_sel == 2'd1);
    wire rd_data   = io_read  && acia && (reg_sel == 2'd0);

    wire push_rx = rx_push && cmd_reg[0] && !rx_full;   // bit 0 = DTR, which also enables the receiver
    wire pop_rx  = rd_data && !rx_empty;

    // ------------------------------------------------- 6551 command decode
    // Datasheets (Documents/Datasheets/, decision 39): bit 0 = DTR (also enables
    // the receiver), bit 1 = IRD (1 disables the receiver/line interrupt),
    // bits 3:2 = TIC (01 = transmitter interrupt on; RTS/break otherwise),
    // bit 4 = echo, bits 7:5 = parity.  The transmitter interrupt is the
    // original card's NMOS 6551; the W65C51N dropped it.
    wire echo        = cmd_reg[4];
    wire rx_irq_en   = !cmd_reg[1] && cmd_reg[0];
    wire line_irq_en = !cmd_reg[1] && cmd_reg[0];
    wire tx_irq_en   = (cmd_reg[3:2] == 2'b01) && cmd_reg[0];

    // ------------------------------------------------- 0x61 readback window
    // Copying 28 bytes takes 28 clk_bus (244 ns); the window is not shifted
    // out until byte 16 of the 64-byte frame (~4.5 us later), so the copy is
    // always finished.  win_buf is small distributed RAM, read by index.
    reg        win_busy = 1'b0;
    reg [4:0]  win_i    = 5'd0;
    reg [5:0]  win_n    = 6'd0;
    reg [7:0]  win_buf  [0:27];
    assign win_data  = win_buf[win_idx];
    assign win_count = win_n;

    // --------------------------------------------------------------- edges
    reg       echo_pend  = 1'b0;
    reg [7:0] echo_byte  = 8'h00;
    reg rx_empty_q = 1'b1;
    wire rx_rise   = rx_empty_q && !rx_empty;
    wire line_edge = (dcd_q != line_dcd) || (dsr_q != line_dsr);
    wire rx_next   = pop_rx && ((rx_wp - rx_rp) != 9'd1);   // bytes remain after this pop
    // Transmitter interrupt: the data register is empty again.  Here that is
    // the tick after a byte went into the FIFO with room left, or the FIFO
    // coming off full.
    reg  tx_wr_q = 1'b0, tx_full_q = 1'b0;
    wire tx_done = (tx_wr_q || tx_full_q) && !tx_full;

    // A status read clears the latch.  Commands that enable a source already
    // active raise it at once, so a driver that programs IRQs after the byte
    // arrived still sees the interrupt.
    always @(posedge clk) begin
        if (rst) begin
            cmd_reg  <= 8'h00;
            ctrl_reg <= 8'h00;
            ovrn     <= 1'b0;
            irq_q    <= 1'b0;
            attn     <= 1'b0;
            // Track the lines through reset instead of forcing them low: the
            // modem's DSR is already high when the CPU is released, and a
            // 0->1 edge there would latch an IRQ the Apple never asked for
            // (the //e monitor's IRQ handler is what a game crashes into).
            dcd_q    <= line_dcd;
            dsr_q    <= line_dsr;
            rx_wp    <= 9'd0;
            rx_rp    <= 9'd0;
            tx_wp    <= 7'd0;
            tx_rp    <= 7'd0;
            win_busy <= 1'b0;
            win_i    <= 5'd0;
            win_n    <= 6'd0;
            rx_empty_q <= 1'b1;
            tx_wr_q    <= 1'b0;
            tx_full_q  <= 1'b0;
            echo_pend  <= 1'b0;
            echo_byte  <= 8'h00;
        end else begin
            tx_wr_q    <= wr_data && !tx_full;
            tx_full_q  <= tx_full;
            dcd_q      <= line_dcd;
            dsr_q      <= line_dsr;
            rx_empty_q <= rx_empty;

            // ---- attention: set by a register write, cleared by a 0x61 read
            if (attn_ack) attn <= 1'b0;
            if (wr_cmd || wr_ctrl) attn <= 1'b1;

            // ---- receive FIFO: Copper pushes, the CPU pops
            if (push_rx) begin
                rx_mem[rx_wp[7:0]] <= rx_data;
                rx_wp <= rx_wp + 9'd1;
            end else if (rx_push && cmd_reg[0] && rx_full) begin
                ovrn <= 1'b1;              // a real 6551 loses the byte too
            end
            if (pop_rx) rx_rp <= rx_rp + 9'd1;

            // ---- transmit FIFO: the CPU pushes, or an echo, or the window copy pops
            if (wr_data && !tx_full) begin
                tx_mem[tx_wp[5:0]] <= d_in;
                tx_wp <= tx_wp + 7'd1;
                if (push_rx && echo) begin
                    echo_pend <= 1'b1;
                    echo_byte <= rx_data;
                end
            end else if (echo_pend && !tx_full) begin
                tx_mem[tx_wp[5:0]] <= echo_byte;
                tx_wp <= tx_wp + 7'd1;
                if (push_rx && echo) begin
                    echo_pend <= 1'b1;
                    echo_byte <= rx_data;
                end else begin
                    echo_pend <= 1'b0;
                end
            end else if (push_rx && echo && !tx_full) begin
                tx_mem[tx_wp[5:0]] <= rx_data;
                tx_wp <= tx_wp + 7'd1;
            end
            if (win_load) begin
                win_busy <= 1'b1;
                win_i    <= 5'd0;
                win_n    <= 6'd0;
            end else if (win_busy) begin
                if (!tx_empty_w) begin
                    win_buf[win_i] <= tx_head;
                    tx_rp   <= tx_rp + 7'd1;
                    win_n   <= win_n + 6'd1;
                    if (win_i == 5'd27) win_busy <= 1'b0;
                    else                win_i    <= win_i + 5'd1;
                end else begin
                    win_busy <= 1'b0;
                end
            end

            // ---- command / control / programmed reset
            if (wr_cmd) begin
                cmd_reg <= d_in;
                // Enabling the receiver interrupt when a byte is already
                // waiting raises it at once (datasheet: IRD=0 and DTR=1).
                if (!d_in[1] && d_in[0] && !rx_empty) irq_q <= 1'b1;
                // Likewise the transmitter interrupt with the register empty:
                // this is how a driver starts an interrupt-driven send.
                if (d_in[3:2] == 2'b01 && d_in[0] && !tx_full) irq_q <= 1'b1;
            end
            if (wr_ctrl) ctrl_reg <= d_in;
            // Programmed reset (W65C51N datasheet, Table 1 and the register
            // reset rows): clears command bits 4:0 and the overrun bit, and
            // nothing else.  DTR drops, so Copper must hear about it.
            if (wr_reset) begin
                ovrn         <= 1'b0;
                cmd_reg[4:0] <= 5'b00000;
                attn         <= 1'b1;
            end
            // A status read clears the latched overrun, as the 6551 does.
            if (rd_status) ovrn <= 1'b0;

            // ---- interrupt latch
            // A 6551 interrupts per received byte.  Copper delivers a tick's
            // worth at once, so a pop that leaves bytes behind is the next
            // byte "arriving": without rx_next a handler that takes one byte
            // per interrupt stalls with the FIFO still holding the rest.
            if (rd_status)                                    irq_q <= 1'b0;
            else if (((rx_rise || rx_next) && rx_irq_en) ||
                     (tx_done && tx_irq_en) ||
                     (line_edge && line_irq_en))              irq_q <= 1'b1;
        end
    end

endmodule

`default_nettype wire
