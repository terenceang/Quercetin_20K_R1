// ============================================================================
// pcpi_applicard.v - PCPI Appli-Card (6 MHz Z-80 Coprocessor + 64 KB RAM)
// Part of Project Quercetin //e 20K (Q2e)
//
// Hardware model (matches MAME src/devices/bus/a2bus/a2applicard.cpp):
//   - No 6502 $Cn00 ROM; communicates exclusively via /DEVSEL ($C0n0-$C0n7):
//       $C0n0 R   : read Z80->6502 latch (to6502), clears stat_6502
//       $C0n1 R   : read 6502->Z80 latch (toz80)
//       $C0n1 W   : write 6502->Z80 latch (toz80), sets stat_z80
//       $C0n2 R   : {stat_z80, 7'b0} (bit 7 = 1 when Z80 has unread byte)
//       $C0n3 R   : {stat_6502, 7'b0} (bit 7 = 1 when 6502 has unread byte)
//       $C0n5 R/W : reset Z80, map 2 KB boot ROM, clear latches & status
//       $C0n7 R/W : pulse Z80 NMI
//   - Dedicated 64 KB Z-80 RAM in DDR3 Region 2 (0 extra BSRAM), plus staged
//     2 KB Z-80 boot ROM (1 BSRAM, mirrored across $0000-$7FFF when rom_en=1;
//     writes to $0000-$7FFF are ignored while rom_en=1).
//   - Z-80 I/O ports (decoded on A[6:5]):
//       IN  $00 : read to6502
//       OUT $00 : write to6502, set stat_6502
//       IN  $20 : read toz80, clear stat_z80
//       IN  $40 : {stat_z80, 6'b0, stat_6502}
//       OUT $60 : rom_en <= data[0] (1 = 2 KB ROM mapped $0000-$7FFF, 0 = RAM)
//   - TV80 core runs at ~6.03 MHz (clk_bus / 19) concurrently with the 65C02.
// ============================================================================
`default_nettype none

module pcpi_applicard #(
    parameter [3:0] SLOT = 4'd5
) (
    input  wire        clk,             // clk_bus (~114.545 MHz)
    input  wire        rst,             // machine reset (resb_rst)

    // 6502 /DEVSEL interface ($C0n0-$C0nF)
    input  wire [3:0]  a,               // a_q[3:0]
    input  wire        sel_io,          // slot_devsel[SLOT]
    input  wire        rd_q,            // 1 = 6502 read, 0 = 6502 write
    input  wire        io_last,         // end-of-cycle strobe (high_last)
    input  wire [7:0]  din,             // 6502 write data
    output reg  [7:0]  dout,            // 6502 read data
    output reg         dout_oe,         // 1 when driving 6502 data bus

    // 64 KB Z-80 RAM via DDR3 Region 2 (ddr3_port.v)
    output reg         pcpi_go    = 1'b0,
    output reg  [15:0] pcpi_addr  = 16'h0000,
    output reg         pcpi_we    = 1'b0,
    output reg  [7:0]  pcpi_wdata = 8'h00,
    input  wire [7:0]  pcpi_rdata,
    input  wire        pcpi_ack,

    // Dynamic 2 KB Z-80 boot ROM staging (Q2E_ROM_ID_PCPI)
    input  wire        pcpi_stage_we,
    input  wire [10:0] pcpi_stage_addr,
    input  wire [7:0]  pcpi_stage_data
);

    // ------------------------------------------------------------------------
    // 2 KB Z-80 Boot ROM (1 BSRAM, dynamically staged from SPIFFS)
    // ------------------------------------------------------------------------
    reg [7:0] boot_rom [0:2047];
`ifdef Q2E_SIM_ROMS   // ROMs are staged by Copper at boot; only the simulator preloads them
    initial $readmemh("roms/pcpi_rom.hex", boot_rom);
`endif
    always @(posedge clk) begin
        if (pcpi_stage_we)
            boot_rom[pcpi_stage_addr] <= pcpi_stage_data;
    end

    // ------------------------------------------------------------------------
    // 6502 <-> Z-80 Mailbox, Status Flags, Reset & NMI
    // ------------------------------------------------------------------------
    reg [7:0] to6502    = 8'h00;
    reg [7:0] toz80     = 8'h00;
    reg       stat_6502 = 1'b0;
    reg       stat_z80  = 1'b0;
    reg       rom_en    = 1'b1;

    // 6502 read mux (combinational; a2_slots registers slot_dout)
    always @(*) begin
        dout    = 8'h00;
        dout_oe = 1'b0;
        if (sel_io && rd_q) begin
            case (a)
                4'h0: begin dout = to6502;           dout_oe = 1'b1; end
                4'h1: begin dout = toz80;            dout_oe = 1'b1; end
                4'h2: begin dout = {stat_z80, 7'd0}; dout_oe = 1'b1; end
                4'h3: begin dout = {stat_6502, 7'd0}; dout_oe = 1'b1; end
                default: ;
            endcase
        end
    end

    wire hit_6502     = io_last && sel_io;
    wire hit_rd_c0n0  = hit_6502 &&  rd_q && (a == 4'h0);
    wire hit_wr_c0n1  = hit_6502 && !rd_q && (a == 4'h1);
    wire hit_reset    = hit_6502 && (a == 4'h5);
    wire hit_nmi      = hit_6502 && (a == 4'h7);

    // ------------------------------------------------------------------------
    // Z-80 Clock Enable (~6.03 MHz = clk_bus / 19) & Software Reset / NMI
    // ------------------------------------------------------------------------
    localparam [4:0] Z80_DIV_MAX = 5'd18; // 114.545 MHz / 19 = 6.029 MHz
    reg [4:0] div = 5'd0;
    always @(posedge clk) begin
        if (rst)                 div <= 5'd0;
        else if (div == Z80_DIV_MAX) div <= 5'd0;
        else                     div <= div + 5'd1;
    end
    wire z80_cen = (div == 5'd0);

    reg [3:0] sw_rst_cnt = 4'd15;
    reg       nmi_hold   = 1'b0;
    wire      z80_rst    = rst || (sw_rst_cnt != 4'd0);
    wire      t80_reset_n = !z80_rst;
    wire      t80_nmi_n   = !nmi_hold;

    // ------------------------------------------------------------------------
    // TV80 Core & Cycle Arbitrator
    // ------------------------------------------------------------------------
    wire [15:0] zA;
    wire [7:0]  zdi, zdout;
    wire        m1_n, mreq_n, iorq_n, rd_n, wr_n, rfsh_n, halt_n, busak_n;

    reg [7:0] rom_q = 8'h00;
    always @(posedge clk) rom_q <= boot_rom[zA[10:0]];

    wire mem_req   = !mreq_n && rfsh_n;
    wire io_req    = !iorq_n && m1_n;
    wire any_req   = mem_req || io_req;
    wire dir_known = !rd_n || !wr_n;

    reg stepped = 1'b0;
    always @(posedge clk) begin
        if (z80_rst || !any_req) stepped <= 1'b0;
        else if (z80_cen)        stepped <= 1'b1;
    end

    reg        served = 1'b0;
    reg        cyc    = 1'b0;
    wire       need   = any_req && !served;
    wire       want   = !z80_rst && need && dir_known && stepped && !cyc;

    wire z80_io_rd_00 = want && io_req && !rd_n && (zA[7:5] == 3'b000);
    wire z80_io_rd_20 = want && io_req && !rd_n && (zA[7:5] == 3'b001);
    wire z80_io_rd_40 = want && io_req && !rd_n && (zA[7:5] == 3'b010);
    wire z80_io_wr_00 = want && io_req && !wr_n && (zA[7:5] == 3'b000);
    wire z80_io_wr_60 = want && io_req && !wr_n && (zA[7:5] == 3'b011);
    wire z80_rom_hit  = want && mem_req && rom_en && !zA[15];
    wire z80_ram_hit  = want && mem_req && !(rom_en && !zA[15]);

    localparam [1:0] SETTLE = 2'd3;
    reg [1:0] settle  = 2'd0;
    reg [7:0] rdata_q = 8'hFF;

    always @(posedge clk) begin
        pcpi_go <= 1'b0;

        if (rst) begin
            to6502     <= 8'h00;
            toz80      <= 8'h00;
            stat_6502  <= 1'b0;
            stat_z80   <= 1'b0;
            rom_en     <= 1'b1;
            sw_rst_cnt <= 4'd15;
            nmi_hold   <= 1'b0;
            served     <= 1'b0;
            cyc        <= 1'b0;
            settle     <= 2'd0;
            rdata_q    <= 8'hFF;
        end else begin
            // Software reset counter & NMI pulse (stepped on z80_cen)
            if (hit_reset) begin
                sw_rst_cnt <= 4'd15;
                rom_en     <= 1'b1;
                to6502     <= 8'h00;
                toz80      <= 8'h00;
                stat_6502  <= 1'b0;
                stat_z80   <= 1'b0;
                nmi_hold   <= 1'b0;
                served     <= 1'b0;
                cyc        <= 1'b0;
                settle     <= 2'd0;
            end else begin
                if (z80_cen && sw_rst_cnt != 4'd0)
                    sw_rst_cnt <= sw_rst_cnt - 4'd1;

                if (hit_nmi)
                    nmi_hold <= 1'b1;
                else if (z80_cen && nmi_hold)
                    nmi_hold <= 1'b0;

                // Mailbox: 6502 -> Z80 (set wins over simultaneous clear)
                if (hit_wr_c0n1) begin
                    toz80    <= din;
                    stat_z80 <= 1'b1;
                end else if (z80_io_rd_20) begin
                    stat_z80 <= 1'b0;
                end

                // Mailbox: Z80 -> 6502 (set wins over simultaneous clear)
                if (z80_io_wr_00) begin
                    to6502    <= zdout;
                    stat_6502 <= 1'b1;
                end else if (hit_rd_c0n0) begin
                    stat_6502 <= 1'b0;
                end

                // ROM enable latch (Z80 OUT $60)
                if (z80_io_wr_60)
                    rom_en <= zdout[0];

                // Settle countdown
                if (settle != 2'd0)
                    settle <= settle - 2'd1;

                // Z80 cycle completion / launch
                if (cyc) begin
                    if (pcpi_ack) begin
                        cyc     <= 1'b0;
                        rdata_q <= pcpi_rdata;
                        settle  <= SETTLE;
                    end
                end else if (want) begin
                    if (io_req) begin
                        served <= 1'b1;
                        settle <= SETTLE;
                        if (!rd_n) begin
                            if (z80_io_rd_00)      rdata_q <= to6502;
                            else if (z80_io_rd_20) rdata_q <= toz80;
                            else if (z80_io_rd_40) rdata_q <= {stat_z80, 6'd0, stat_6502};
                            else                   rdata_q <= 8'hFF;
                        end
                    end else if (z80_rom_hit) begin
                        served <= 1'b1;
                        settle <= SETTLE;
                        if (!rd_n) rdata_q <= rom_q;
                    end else if (z80_ram_hit) begin
                        cyc        <= 1'b1;
                        served     <= 1'b1;
                        pcpi_go    <= 1'b1;
                        pcpi_addr  <= zA;
                        pcpi_we    <= !wr_n;
                        pcpi_wdata <= zdout;
                    end
                end

                if (!any_req || z80_rst)
                    served <= 1'b0;
            end
        end
    end

    wire wait_n = !(cyc || need || settle != 2'd0);
    assign zdi  = rdata_q;

    tv80s u_cpu (
        .reset_n(t80_reset_n),
        .clk(clk),
        .cen(z80_cen),
        .wait_n(wait_n),
        .int_n(1'b1),
        .nmi_n(t80_nmi_n),
        .busrq_n(1'b1),
        .m1_n(m1_n),
        .mreq_n(mreq_n),
        .iorq_n(iorq_n),
        .rd_n(rd_n),
        .wr_n(wr_n),
        .rfsh_n(rfsh_n),
        .halt_n(halt_n),
        .busak_n(busak_n),
        .A(zA),
        .di(zdi),
        .dout(zdout)
    );

    // synthesis translate_off
    wire unused = &{1'b0, SLOT, halt_n, busak_n};
    // synthesis translate_on

endmodule

`default_nettype wire
