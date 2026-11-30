// ============================================================================
//  prodos_hd.v -- slot 7 ProDOS block device: two 32 MB volumes in the DDR3
//
//  The volumes are 65,536 blocks of 512 bytes each at the top of the DDR3,
//  two bytes per 16-bit word (src/ddr3_port.v, hd_*: word address {drive,
//  block, word}, low byte = even byte).  They are files on Copper's SD card.
//  READ asks Copper for the block (rb_go, through telemetry), Copper streams it
//  into the DDR3 (SPI cmd 0x38), and the data port then streams straight from
//  the DDR3, so there is no block buffer.  A read of $C0F0 hands over the byte
//  fetched last and asks for the next; a write posts the byte.  The driver's
//  copy loops take ~14 CPU cycles a byte against well under 1 us for a DDR3
//  request, so the next byte is always there in time.
//
//  $C0F0  data: read or write the byte at the pointer, then advance it
//  $C0F1  block number, low      $C0F2  block number, high
//  $C0F3  write 1: pointer to 0, fetch the block from the TF card, then byte 0
//         (READ); write 0: pointer to 0 and arm wr_mode if present & writable
//         (WRITE); anything else: pointer to 0 and disarm wr_mode
//  $C0F4  status: bit 7 busy (a DDR3 request, or the block coming from or
//         going back to the TF card), bit 2 write-protected (present && ro),
//         bit 1 the selected drive has a volume, bit 0 the last READ or WRITE
//         could not reach the card
//  $C0F5  drive: 0 or 1
//  $C0F6/$C0F7  read: the selected drive's size in blocks, low/high (0 with no
//         volume); the block driver's STATUS and the SmartPort's report it
//  $C0F7  write: clear the profile below
//  $C0F8-$C0FF  profile, 16-bit little-endian, in 256-clock units (9.48 us,
//         saturating at 65,535 = 0.62 s): last READ, worst READ, last WRITE,
//         worst WRITE.  A READ counts from $C0F3 to its block being in the
//         DDR3 (~0 for the remembered block), a WRITE from byte 511 to the
//         card having it; both include waiting behind other card work.  The
//         debugger reads them without side effects (@c0f0 then m: the
//         last eight bytes of the line).
//
//  Writing byte 511 of a block raises wb_go; Copper reads the block back out of
//  the DDR3, saves it, and only then does busy drop (PRD 10.2).
//
//  ROM: $C700-$C7FF and the $C800-$CFFF expansion ROM (the card claims it
//  on any $C7xx access): a boot that reads
//  block 0 of drive 1, the ProDOS block driver ($C7FF = $29, so $C729) and
//  a SmartPort at $C72C.  The source is src/prodos_hd_rom.s, with the
//  signature and ID bytes and what ProDOS and the SmartPort expect of them;
//  tools/hdrom.py assembles it into src/prodos_hd_rom.vh, included here,
//  and tools/hdrom_test.py runs it against a model of these registers.
// ============================================================================

`default_nettype none

module prodos_hd (
    input  wire        clk,
    input  wire        reset,
    input  wire        bus_cycle,     // the end of a CPU cycle
    input  wire        sel_io,        // slot /DEVSEL ($C0n0-$C0nF)
    input  wire        cpu_we,
    input  wire [15:0] addr,
    input  wire [7:0]  cpu_di,
    input  wire [1:0]  present,       // per drive (Copper)
    input  wire [1:0]  ro,            // per drive write-protected (Copper)
    input  wire [15:0] size0,         // blocks in each drive's file (Copper)
    input  wire [15:0] size1,
    output reg  [7:0]  rom_data = 8'h00, // $C700-$C7FF and $C800-$CFFF (registered)
    output wire [7:0]  io_data,       // $C0F0-$C0FF
    output reg         hd_go,
    output reg  [24:0] hd_addr,
    output reg         hd_we,
    output reg  [1:0]  hd_be,
    output reg  [15:0] hd_wdata,
    input  wire [15:0] hd_rdata,
    input  wire        hd_ack,        // shared with the SD side: only ours while busy
    output reg         wb_go,         // to Copper: write this block back
    output reg         wb_drv,
    output reg  [15:0] wb_blk,        // the block, for wb_go and rb_go
    output reg         rb_go,         // to Copper: this block into the DDR3
    input  wire        rb_ok,
    input  wire        sd_busy,
    input  wire        hd_port_busy    // the DDR3 HD port is owned by the SD side
);

`include "src/prodos_hd_rom.vh"
    // Registered ROM read: breaks the 8-level combinational LUT-ROM -> slot_dout
    // critical path (a_q is stable for 56 clk_bus cycles on every $Cxxx access).
    always @(posedge clk)
        rom_data <= addr[11] ? hd_rom_c8(addr[9:0]) : hd_rom_c7(addr[7:0]);

    reg [15:0] blk  = 16'd0;
    reg [8:0]  ptr  = 9'd0;
    reg        drv  = 1'b0;
    reg        busy = 1'b0;
    reg        hi   = 1'b0;            // the byte fetched is the word's high one
    reg        wb_pend = 1'b0;
    reg        fill = 1'b0;            // a READ waits for Copper to deliver its block
    reg        wr_mode = 1'b0;         // 1 after $C0F3 == 0 on present writable drive: accept $C0F0 writes, ignore dummy reads
    reg [7:0]  data = 8'd0;

    // the profile
    reg [23:0] pt = 24'd0;             // clocks since the timed READ or WRITE began
    reg        pt_sat = 1'b0;          // registered saturation flag (breaks timing critical path)
    reg        pw = 1'b0;              // timing a WRITE
    /* A request that could not go out because the SD side owned the HD port.
     * The port used to just drop the CPU's go pulse in that window, while `busy`
     * was already set, so the ProDOS driver polled $C0F4 for ever.  Holding the
     * issue here (rather than widening q2e.v's arbiter mux, which is on the
     * clk_bus critical path) keeps hd_go a register output. */
    reg        go_pend = 1'b0;
    reg [15:0] rd_last = 16'd0, rd_max = 16'd0, wr_last = 16'd0, wr_max = 16'd0;
    wire [15:0] pt_u = pt[23:8];
    // The $C0F3 READ trigger is decoded one tick after the write, so the 8-bit
    // cpu_di compare is not on the pt register's path (the debugger DMA writes
    // $C0F3 through cpu_di).  The pointer reset stays same-cycle.
    reg        io_hit3_q = 1'b0;
    reg        read_cmd_q = 1'b0;

    wire st_busy = busy || fill || wb_pend || wb_go || rb_go || sd_busy;
    reg [7:0] io_r;
    always @(*)
        case (addr[3:0])
            4'h0: io_r = data;
            4'h4: io_r = {st_busy, 4'd0, (present[drv] && ro[drv]), present[drv], ~rb_ok};
            4'h6: io_r = present[drv] ? (drv ? size1[7:0]  : size0[7:0])  : 8'h00;
            4'h7: io_r = present[drv] ? (drv ? size1[15:8] : size0[15:8]) : 8'h00;
            4'h8: io_r = rd_last[7:0];  4'h9: io_r = rd_last[15:8];
            4'hA: io_r = rd_max[7:0];   4'hB: io_r = rd_max[15:8];
            4'hC: io_r = wr_last[7:0];  4'hD: io_r = wr_last[15:8];
            4'hE: io_r = wr_max[7:0];   4'hF: io_r = wr_max[15:8];
            default: io_r = 8'h00;
        endcase
    assign io_data = io_r;

    wire       io_hit = bus_cycle && sel_io;
    wire [8:0] nptr   = ptr + 9'd1;

    always @(posedge clk) begin
        hd_go <= 1'b0;
        wb_go <= 1'b0;
        rb_go <= 1'b0;
        io_hit3_q <= io_hit && !st_busy && (addr[3:0] == 4'h3) && cpu_we;
        read_cmd_q <= (cpu_di == 8'd1);

        /* Issue a held request as soon as the SD side lets go of the HD port.
         * hd_go is a one-clock pulse, still a register output. */
        if (go_pend && !hd_port_busy) begin
            hd_go   <= 1'b1;
            go_pend <= 1'b0;
        end

        if (!pt_sat) begin
            pt <= pt + 24'd1;
            if (pt == 24'hFFFFFE) pt_sat <= 1'b1;
        end
        // a WRITE is done when the card has it (wb_go is up the clock before
        // sd_busy is)
        if (pw && !wb_pend && !wb_go && !sd_busy) begin
            pw      <= 1'b0;
            wr_last <= pt_u;
            if (pt_u > wr_max) wr_max <= pt_u;
        end
        if (hd_ack && busy) begin
            busy <= 1'b0;
            if (!hd_we) data <= hi ? hd_rdata[15:8] : hd_rdata[7:0];
        end
        if (reset) begin
            busy    <= 1'b0;
            ptr     <= 9'd0;
            wb_pend <= 1'b0;
            fill    <= 1'b0;
            wr_mode <= 1'b0;
            go_pend <= 1'b0;
            io_hit3_q <= 1'b0;
            read_cmd_q <= 1'b0;
        end else begin
            // the block is in the DDR3 (rb_go is still up the clock before
            // sd_busy is): fetch byte 0
            if (fill && !rb_go && !sd_busy) begin
                fill <= 1'b0;
                rd_last <= pt_u;
                if (pt_u > rd_max) rd_max <= pt_u;
                if (rb_ok) begin
                    hd_we   <= 1'b0;
                    hd_addr <= {wb_drv, wb_blk, 8'd0};
                    hi      <= 1'b0;
                    busy    <= 1'b1;
                    go_pend <= 1'b1;
                end
            end
            if (wb_pend && !busy && !sd_busy) begin
                wb_go   <= 1'b1;
                wb_pend <= 1'b0;
            end
            if (io_hit) begin
                // ponytail: one request at a time with no queue; the driver's
                // byte loops leave ~14 us between requests, so one is never
                // still out when the next comes.
                case (addr[3:0])
                    // Strict mode gating: writes to $C0F0 are only accepted when
                    // wr_mode == 1 (armed by $C0F3 = 0), so stray writes to $C0F0
                    // (e.g. silenced speaker loops) can never corrupt DDR3 or fire
                    // wb_pend onto the last-read SD block.  When wr_mode == 1,
                    // reads (6502 STA abs,X dummy reads) are ignored.
                    4'h0: if (wr_mode ? cpu_we : !cpu_we) begin
                        hd_we    <= cpu_we;
                        hd_be    <= ptr[0] ? 2'b10 : 2'b01;
                        hd_wdata <= {cpu_di, cpu_di};
                        hd_addr  <= {drv, blk, cpu_we ? ptr[8:1] : nptr[8:1]};
                        hi       <= nptr[0];
                        busy     <= 1'b1;
                        go_pend  <= 1'b1;
                        ptr      <= nptr;
                        if (cpu_we && ptr == 9'd511) begin
                            wr_mode <= 1'b0;
                            pt      <= 24'd0;
                            pt_sat  <= 1'b0;
                            pw      <= 1'b1;
                            wb_pend <= 1'b1;
                            wb_drv  <= drv;
                            wb_blk  <= blk;
                        end
                    end
                    4'h1: if (cpu_we && !st_busy) blk[7:0]  <= cpu_di;
                    4'h2: if (cpu_we && !st_busy) blk[15:8] <= cpu_di;
                    4'h3: if (cpu_we && !st_busy) begin ptr <= 9'd0; wr_mode <= (cpu_di == 8'd0) && present[drv] && !ro[drv]; end
                    4'h5: if (cpu_we && !st_busy) drv <= cpu_di[0];
                    4'h7: if (cpu_we) begin
                        rd_last <= 16'd0; rd_max <= 16'd0; wr_last <= 16'd0; wr_max <= 16'd0;
                    end
                    default: ;
                endcase
            end
            // The $C0F3 READ setup lands one tick after the write; ptr was reset
            // in the write cycle itself, so the first $C0F0 read still sees 0.
            if (io_hit3_q && read_cmd_q) begin
                pt      <= 24'd0;
                pt_sat  <= 1'b0;
                rb_go   <= 1'b1;
                wb_drv  <= drv;
                wb_blk  <= blk;
                fill    <= 1'b1;
            end
        end
    end

endmodule

`default_nettype wire
