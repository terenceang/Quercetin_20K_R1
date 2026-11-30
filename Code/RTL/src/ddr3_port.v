// DDR3 arbiter and interface for Quercetin 20K.
// Wraps Gowin's DDR3 Memory Interface IP (GW2A-18C: 400 MHz DDR3-800, 1:4 native interface, BL8 bursts)
// and arbitrates between four clients:
//   1. Video: 40-byte line buffer fill (highest priority, five BL8 burst reads during blanking)
//   2. CPU: Aux RAM and Language Card (Region 0: 0..128 KB)
//   3. Disk II image store: Floppy Drive 1 and 2 (Region 1: 0x0040_0000, 16-bit words)
//   4. ProDOS Hard Disk: HD1 and HD2 32 MB volumes (Region 4: upper 64 MB, 16-bit words with byte enable)
//      The same port, with hd_fb, writes the boot splash framebuffer (Region 3).
// The boot splash framebuffer: 720 x 480 bytes in Region 3, one line per 512
// words.  While the splash shows, each line is fetched (45 BL8 bursts, all 16
// bytes of each) into a two-line buffer during the line before it.
`timescale 1ps / 1ps
`default_nettype none

`include "src/ddr3_defs.vh"

module ddr3_port (
    input  wire        clk27,
    input  wire        clk,
    output wire        ready,          // calibrated and passed self-test
    output wire        fill_done,      // toggles when a 5-burst video fill completes

    // 1. CPU port (src/a2_bus.v: aux RAM & language card; RAMWorks banks 1..255)
    input  wire        go,
    input  wire        we,
    input  wire [25:0] addr,
    input  wire [7:0]  wdata,
    output reg         busy = 1'b0,
    output reg  [7:0]  rdata = 8'h00,

    // 2. Video line buffer
    input  wire        vclk,
    input  wire        fill_start,     // pulse, vclk domain
    input  wire [15:0] fill_addr,      // aux address
    input  wire [5:0]  vcol,
    output reg  [7:0]  vdata = 8'h00,

    // 2b. Splash framebuffer lines (vclk): fetch line fb_fill_line into the half
    //     of the buffer it selects (its bit 0); read 4 pixels at {half, x/4}.
    input  wire        fb_fill_start,  // pulse, vclk domain
    input  wire [8:0]  fb_fill_line,   // 0..479
    input  wire [8:0]  fb_raddr,
    output reg  [31:0] fb_rdata = 32'd0,

    // 3. Disk ][ image store (src/disk2/disk2_store.v)
    input  wire        dsk_go,
    input  wire [21:0] dsk_addr,
    input  wire        dsk_we,
    input  wire [15:0] dsk_wdata,
    output reg  [15:0] dsk_rdata = 16'h0000,
    output reg         dsk_ack = 1'b0,

    // 4. ProDOS HD port
    input  wire        hd_go,
    input  wire [24:0] hd_addr,
    input  wire        hd_we,
    input  wire [1:0]  hd_be,
    input  wire [15:0] hd_wdata,
    input  wire        hd_fb,          // with hd_go: the word is framebuffer word hd_addr[17:0]
    output reg  [15:0] hd_rdata = 16'h0000,
    output reg         hd_ack = 1'b0,

    // 5. Block read: one BL8 burst (8 words), used by the disk readback.  The
    //    address must be 8-word aligned; the client selects the words it needs.
    input  wire        blk_go,
    input  wire [25:0] blk_addr,
    output reg  [127:0] blk_rdata = 128'd0,
    output reg         blk_ack = 1'b0,

    // 6. PCPI Appli-Card 64 KB Z-80 RAM (Region 2: 0x0080_0000, byte 0 of each word)
    input  wire        pcpi_go,
    input  wire [15:0] pcpi_addr,
    input  wire        pcpi_we,
    input  wire [7:0]  pcpi_wdata,
    output reg  [7:0]  pcpi_rdata = 8'h00,
    output reg         pcpi_ack = 1'b0,

    // Diagnostics
    output wire [31:0] diag,

    // DDR3 physical pins (Tang Primer 20K GW2A-18C SOM)
    inout  wire [15:0] DDR3_DQ,
    inout  wire [1:0]  DDR3_DQS,
    inout  wire [1:0]  DDR3_DQS_n,
    output wire [13:0] DDR3_A,
    output wire [2:0]  DDR3_BA,
    output wire        DDR3_nCS, DDR3_nRAS, DDR3_nCAS, DDR3_nWE,
    output wire        DDR3_CK, DDR3_CK_n, DDR3_CKE, DDR3_nRESET, DDR3_ODT,
    output wire [1:0]  DDR3_DM
);
    localparam LINE_BYTES = 40;
    localparam [5:0] FB_LAST = 6'd44;  // 45 bursts x 16 bytes = one 720-byte line
    localparam [1:0] OP_RD = 2'd0, OP_WR = 2'd1, OP_FILL = 2'd2, OP_BLK = 2'd3;
    localparam [2:0] K_FILL = 3'd1, K_WR = 3'd2, K_RD = 3'd3, K_PCPI = 3'd4, K_DSK = 3'd5, K_HD = 3'd6,
                     K_BLK = 3'd7;

    // ------------------------------------------------------- PLL
    wire ddr_memory_clk, ddr_lock;
    rPLL #(`DDR3_PLL_PARAMS) u_ddr_pll (
        .CLKIN(clk27), .CLKOUT(ddr_memory_clk), .CLKOUTP(), .CLKOUTD(),
        .CLKOUTD3(), .LOCK(ddr_lock),
        .RESET(1'b0), .RESET_P(1'b0), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
        .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );

    reg [7:0] ip_rst_cnt = 8'd0;       // 128 clk27 cycles after PLL lock
    wire      ip_rst_n = ip_rst_cnt[7];
    always @(posedge clk27 or negedge ddr_lock)
        if (!ddr_lock)      ip_rst_cnt <= 8'd0;
        else if (!ip_rst_n) ip_rst_cnt <= ip_rst_cnt + 8'd1;

    // =========================================================================
    // Bus side (clk): Arbiter between Video, CPU, Disk II, and ProDOS HD
    // =========================================================================
    reg         req_t = 1'b0;
    reg  [1:0]  req_op = OP_RD;
    reg  [25:0] req_addr = 26'd0;
    reg  [15:0] req_wdata = 16'd0;
    reg  [1:0]  req_be = 2'b11;
    reg         req_fb = 1'b0;         // with OP_FILL: a framebuffer line (45 bursts, all bytes)
    wire        ack_t_m;
    reg  [2:0]  ack_s = 3'd0;
    reg  [1:0]  rdy_s = 2'd0;
    wire        ddr_ready;
    wire [15:0] ddr_rdata;

    always @(posedge clk) begin
        ack_s <= {ack_s[1:0], ack_t_m};
        rdy_s <= {rdy_s[0], ddr_ready};
    end
    assign ready = rdy_s[1];
    wire ack_edge = ack_s[2] ^ ack_s[1];

    reg        op_busy = 1'b0;
    reg [2:0]  kind = K_RD;

    // Client request queues
    reg        fill_pend = 1'b0;
    reg [15:0] fill_base = 16'd0;

    // fill_start is from vclk.  Raw, flops in the arbiter below could read it differently on
    // one edge, setting op_busy with no request sent: the CPU then holds in PHI2 high for good.
    reg        fill_t = 1'b0;
    reg [15:0] fill_addr_v = 16'd0;    // settled long before fill_go reads it
    always @(posedge vclk)
        if (fill_start) begin
            fill_t      <= ~fill_t;
            fill_addr_v <= fill_addr;
        end
    reg  [2:0] fill_s = 3'd0;
    always @(posedge clk) fill_s <= {fill_s[1:0], fill_t};
    wire fill_go = fill_s[2] ^ fill_s[1];

    // The framebuffer line request crosses the same way.
    reg        fbf_t = 1'b0;
    reg  [8:0] fbf_line_v = 9'd0;
    always @(posedge vclk)
        if (fb_fill_start) begin
            fbf_t      <= ~fbf_t;
            fbf_line_v <= fb_fill_line;
        end
    reg  [2:0] fbf_s = 3'd0;
    always @(posedge clk) fbf_s <= {fbf_s[1:0], fbf_t};
    wire fbf_go = fbf_s[2] ^ fbf_s[1];
    reg        fbf_pend = 1'b0;
    reg  [8:0] fbf_line = 9'd0;

    reg        cpu_wr_pend = 1'b0;
    reg        cpu_rd_pend = 1'b0;
    reg [25:0] cpu_a       = 26'd0;
    reg [7:0]  cpu_d       = 8'd0;

    reg        dsk_pend = 1'b0;
    reg [21:0] dsk_a_q  = 22'd0;
    reg        dsk_we_q = 1'b0;
    reg [15:0] dsk_d_q  = 16'd0;

    reg        hd_pend  = 1'b0;
    reg [24:0] hd_a_q   = 25'd0;
    reg        hd_we_q  = 1'b0;
    reg        hd_fb_q  = 1'b0;
    reg [1:0]  hd_be_q  = 2'b11;
    reg [15:0] hd_d_q   = 16'd0;

    reg        blk_pend = 1'b0;
    reg [25:0] blk_a_q  = 26'd0;

    reg        pcpi_pend = 1'b0;
    reg [15:0] pcpi_a_q  = 16'd0;
    reg        pcpi_we_q = 1'b0;
    reg [7:0]  pcpi_d_q  = 8'd0;

    always @(posedge clk) begin
        dsk_ack  <= 1'b0;
        hd_ack   <= 1'b0;
        blk_ack  <= 1'b0;
        pcpi_ack <= 1'b0;

        // Video line fill request
        if (fill_go && ready) begin
            fill_pend <= 1'b1;
            fill_base <= fill_addr_v;
        end
        if (fbf_go && ready) begin
            fbf_pend <= 1'b1;
            fbf_line <= fbf_line_v;
        end

        // CPU request
        if (go && ready) begin
            busy  <= 1'b1;
            cpu_a <= addr;
            if (we) begin
                cpu_wr_pend <= 1'b1;
                cpu_d       <= wdata;
            end else begin
                cpu_rd_pend <= 1'b1;
            end
        end

        // Disk II store request
        if (dsk_go) begin
            if (ready) begin
                dsk_pend <= 1'b1;
                dsk_a_q  <= dsk_addr;
                dsk_we_q <= dsk_we;
                dsk_d_q  <= dsk_wdata;
            end else begin
                dsk_ack   <= 1'b1;
                dsk_rdata <= 16'hFFFF;
            end
        end

        // ProDOS HD request
        if (hd_go) begin
            if (ready) begin
                hd_pend  <= 1'b1;
                hd_a_q   <= hd_addr;
                hd_we_q  <= hd_we;
                hd_fb_q  <= hd_fb;
                hd_be_q  <= hd_be;
                hd_d_q   <= hd_wdata;
            end else begin
                hd_ack   <= 1'b1;
                hd_rdata <= 16'hFFFF;
            end
        end

        // Block read request (one BL8 burst)
        if (blk_go && ready) begin
            blk_pend <= 1'b1;
            blk_a_q  <= blk_addr;
        end

        // PCPI Appli-Card 64 KB Z-80 RAM request (Region 2)
        if (pcpi_go) begin
            if (ready) begin
                pcpi_pend <= 1'b1;
                pcpi_a_q  <= pcpi_addr;
                pcpi_we_q <= pcpi_we;
                pcpi_d_q  <= pcpi_wdata;
            end else begin
                pcpi_ack   <= 1'b1;
                pcpi_rdata <= 8'hFF;
            end
        end

        // Operation completion handshake
        if (op_busy) begin
            if (ack_edge) begin
                op_busy <= 1'b0;
                case (kind)
                    K_WR: begin
                        cpu_wr_pend <= 1'b0;
                        busy        <= 1'b0;
                    end
                    K_RD: begin
                        rdata       <= ddr_rdata[7:0];
                        cpu_rd_pend <= 1'b0;
                        busy        <= 1'b0;
                    end
                    K_DSK: begin
                        dsk_rdata <= ddr_rdata;
                        dsk_pend  <= 1'b0;
                        dsk_ack   <= 1'b1;
                    end
                    K_HD: begin
                        hd_rdata <= ddr_rdata;
                        hd_pend  <= 1'b0;
                        hd_ack   <= 1'b1;
                    end
                    K_BLK: begin
                        blk_ack <= 1'b1;
                    end
                    K_PCPI: begin
                        pcpi_rdata <= ddr_rdata[7:0];
                        pcpi_pend  <= 1'b0;
                        pcpi_ack   <= 1'b1;
                    end
                    default: ;
                endcase
            end
        end else if (ready) begin
            // Priority Arbiter:
            // 1. Video line fill (time-critical during scanline blanking)
            // 2. CPU write
            // 3. CPU read
            // 4. Disk II floppy store (Region 1)
            // 5. ProDOS hard disk (Region 4)
            if (fill_pend && !fill_go) begin
                kind      <= K_FILL;
                req_op    <= OP_FILL;
                req_fb    <= 1'b0;
                req_addr  <= {10'd0, fill_base};
                fill_pend <= 1'b0;
                op_busy   <= 1'b1;
                req_t     <= ~req_t;
            end else if (fbf_pend && !fbf_go) begin
                kind      <= K_FILL;
                req_op    <= OP_FILL;
                req_fb    <= 1'b1;
                req_addr  <= {4'b0011, 4'd0, fbf_line, 9'd0};   // Region 3, 512 words a line
                fbf_pend  <= 1'b0;
                op_busy   <= 1'b1;
                req_t     <= ~req_t;
            end else if (cpu_wr_pend) begin
                kind      <= K_WR;
                req_op    <= OP_WR;
                req_addr  <= cpu_a;
                req_wdata <= {8'd0, cpu_d};
                req_be    <= 2'b01;             // byte 0 of the word
                op_busy   <= 1'b1;
                req_t     <= ~req_t;
            end else if (cpu_rd_pend) begin
                kind      <= K_RD;
                req_op    <= OP_RD;
                req_addr  <= cpu_a;
                op_busy   <= 1'b1;
                req_t     <= ~req_t;
            end else if (dsk_pend) begin
                kind      <= K_DSK;
                req_op    <= dsk_we_q ? OP_WR : OP_RD;
                req_addr  <= {4'b0001, dsk_a_q};    // Region 1 (Floppy images)
                req_wdata <= dsk_d_q;
                req_be    <= 2'b11;
                op_busy   <= 1'b1;
                req_t     <= ~req_t;
            end else if (hd_pend) begin
                kind      <= K_HD;
                req_op    <= hd_we_q ? OP_WR : OP_RD;
                req_addr  <= hd_fb_q ? {4'b0011, 4'd0, hd_a_q[17:0]}  // Region 3 (splash framebuffer)
                                     : {1'b1, hd_a_q};                  // Region 4 (ProDOS HD 32 MB volumes)
                req_wdata <= hd_d_q;
                req_be    <= hd_be_q;
                op_busy   <= 1'b1;
                req_t     <= ~req_t;
            end else if (blk_pend) begin
                kind      <= K_BLK;
                req_op    <= OP_BLK;
                req_addr  <= blk_a_q;
                op_busy   <= 1'b1;
                req_t     <= ~req_t;
                blk_pend  <= 1'b0;
            end else if (pcpi_pend) begin
                kind      <= K_PCPI;
                req_op    <= pcpi_we_q ? OP_WR : OP_RD;
                req_addr  <= {4'b0010, 6'd0, pcpi_a_q};   // Region 2 (PCPI 64 KB Z-80 RAM)
                req_wdata <= {8'd0, pcpi_d_q};
                req_be    <= 2'b01;
                op_busy   <= 1'b1;
                req_t     <= ~req_t;
            end
        end
    end

    // =========================================================================
    // Video side (vclk): 40-byte line buffer
    // =========================================================================
    // Dual-clock distributed RAM (RAM16SDP4, 320 bits, its read is asynchronous): written
    // on mclk (the DDR3 IP clock) during OP_FILL and read on vclk (the pixel clock).  Both sides are free-running and unrelated, so no
    // timing analysis covers this; what makes it safe is the fill *window* the two
    // users schedule around each other in q2e.v (cap_window) and the blanking
    // interval video_generator.v waits for.  A fill and a read of the same line
    // must never overlap, and that is a protocol between the modules, not a
    // synchroniser.  Changing either side's window breaks the picture.
    reg [63:0] linebuf [0:LINE_BYTES/8-1];
    wire [63:0] line_word = linebuf[vcol[5:3]];
    always @(posedge vclk) begin
        vdata <= line_word[{vcol[2:0], 3'd0} +: 8];
    end

    // The framebuffer's two-line buffer: one block RAM, written on mclk, read on
    // vclk.  Like linebuf, the safety is a schedule, not a synchroniser: line
    // N+1 is fetched into the other half during line N (fb_video.v).
    reg [31:0] fbline [0:511];
    always @(posedge vclk) fb_rdata <= fbline[fb_raddr];

    // =========================================================================
    // DDR side (mclk): Command scheduler & IP interface
    // =========================================================================
    wire        mclk;
    reg  [1:0]  req_s = 2'd0;
    reg         req_seen = 1'b0;
    reg         ack_t = 1'b0;
    reg  [15:0] rdata_w = 16'd0;
    assign ack_t_m   = ack_t;
    assign ddr_rdata = rdata_w;

    wire         m_calib, m_cmd_ready, m_wr_rdy, m_rd_valid;
    wire [127:0] m_rd_data;
    reg          m_wr = 1'b0;
    reg  [25:0]  m_addr = 26'd0;
    reg  [15:0]  m_wd = 16'd0;
    reg  [15:0]  m_mask = 16'h0000;

    localparam [1:0] E_IDLE = 2'd0, E_CMD = 2'd1, E_RD = 2'd2;
    reg  [1:0]  e = E_IDLE;
    reg  [1:0]  op = OP_RD;
    reg         open = 1'b0;
    reg  [5:0]  fb = 6'd0;              // burst of the fill: 0..4, or 0..FB_LAST for a framebuffer line
    reg         m_fb = 1'b0;            // the fill is a framebuffer line
    reg         fill_done_t = 1'b0;
    assign fill_done = fill_done_t;
    reg  [2:0]  boot_idx = 3'd0;       // sparse bank/row walk in the boot test
    reg  [11:0] wd = 12'd0;            // command watchdog (mclk cycles)
    reg         ddr_fault = 1'b0;      // a command was aborted
    wire        wd_hit = (wd == 12'hFFF) && (e != E_IDLE) && init_done && !ddr_fault;

    wire         m_cmd_en = (e == E_CMD) && m_cmd_ready && (!m_wr || m_wr_rdy);
    wire [15:0]  m_word   = m_rd_data[{m_addr[2:0], 4'd0} +: 16];

    // Self-test pattern check after calibration
    reg         init_done = 1'b0;
    reg  [1:0]  tst = 2'd0;
    reg         tbad = 1'b0;
    reg  [15:0] tval = 16'd0;
    function [15:0] pat(input [2:0] i);
        pat = 16'h5AA5 ^ ({13'd0, i} * 16'h1111);
    endfunction
    reg  [127:0] t_want;
    integer k;
    always @* for (k = 0; k < 8; k = k + 1)
        t_want[16*k +: 16] = (tst[1] && k == 3) ? 16'hC33C : pat(k[2:0]);
    reg  [15:0]  t_bad_word;
    reg          t_ok;
    always @* begin
        t_ok = 1'b1; t_bad_word = 16'd0;
        for (k = 7; k >= 0; k = k - 1)
            if (m_rd_data[16*k +: 16] != t_want[16*k +: 16]) begin
                t_ok = 1'b0; t_bad_word = m_rd_data[16*k +: 16];
            end
    end
    wire testing = !init_done;

    always @(posedge mclk) begin
        req_s <= {req_s[0], req_t};

        // A stalled IP must not hold PHI2 forever.  ~4096 mclk cycles is far
        // beyond a normal op (a 5-burst fill is well under 1 us), so a hit means
        // the IP stopped answering: release the clk side and drop the command.
        // A burst's data restarts it, so the limit is per burst, not per 45-burst line.
        if (e != E_IDLE && init_done && !ddr_fault && !(e == E_RD && m_rd_valid)) begin
            if (wd != 12'hFFF) wd <= wd + 12'd1;
        end else begin
            wd <= 12'd0;
        end
        if (wd_hit) begin
            ack_t     <= ~ack_t;
            e         <= E_IDLE;
            open      <= 1'b0;
            ddr_fault <= 1'b1;
        end else case (e)
            E_IDLE:
                if (testing) begin
                    if (m_calib && !tbad) begin
                        m_addr <= 26'h0C00000 + {5'd0, boot_idx, 18'd0}; // Region 3 rows
                        m_wr   <= !tst[0];                              // steps 0, 2 write
                        m_mask <= (tst == 2'd2) ? 16'hFF3F : 16'h0000; // step 2: word 3 only
                        e <= E_CMD;
                    end
                end else if (req_s[1] != req_seen) begin
                    req_seen <= req_s[1];
                    op     <= req_op;
                    m_addr <= req_addr;
                    m_wd   <= req_wdata;
                    m_wr   <= (req_op == OP_WR);
                    m_mask <= ~({14'd0, req_be} << {req_addr[2:0], 1'b0});
                    m_fb   <= req_fb;
                    fb     <= 6'd0;
                    open   <= 1'b1;
                    e <= E_CMD;
                end
            E_CMD:
                if (m_cmd_en) begin
                    if (!m_wr) e <= E_RD;
                    else begin
                        e <= E_IDLE;
                        if (testing) tst <= tst + 1'b1;
                        else begin open <= 1'b0; ack_t <= ~ack_t; end
                    end
                end
            E_RD:
                if (m_rd_valid) begin
                    e <= E_IDLE;
                    if (testing) begin
                        tst <= tst + 1'b1;
                        if (!t_ok) begin tbad <= 1'b1; tval <= t_bad_word; end
                        else if (tst == 2'd3) begin
                            // Eight well-separated rows: the old test proved
                            // calibration at one address only.
                            if (boot_idx == 3'd7) init_done <= 1'b1;
                            else                  boot_idx <= boot_idx + 3'd1;
                        end
                    end else if (op == OP_FILL) begin
                        if (fb == (m_fb ? FB_LAST : 6'd4)) begin
                            open <= 1'b0; ack_t <= ~ack_t;
                            if (!m_fb) fill_done_t <= ~fill_done_t;    // the line buffer is whole
                        end else begin
                            fb <= fb + 6'd1;
                            m_addr <= m_addr + 26'd8;
                            e <= E_CMD;
                        end
                    end else if (op == OP_BLK) begin
                        blk_rdata <= m_rd_data;
                        open <= 1'b0; ack_t <= ~ack_t;
                    end else begin
                        rdata_w <= m_word;
                        open <= 1'b0; ack_t <= ~ack_t;
                    end
                end
            default: e <= E_IDLE;
        endcase
    end
    assign ddr_ready = init_done;

    // Line fill bursts into linebuf
    reg [63:0] fill_bytes;
    integer fk;
    always @* for (fk = 0; fk < 8; fk = fk + 1) fill_bytes[8*fk +: 8] = m_rd_data[16*fk +: 8];
    always @(posedge mclk)
        if (e == E_RD && m_rd_valid && !testing && op == OP_FILL && !m_fb) linebuf[fb[2:0]] <= fill_bytes;

    // A framebuffer burst is 128 bits; the block RAM takes 32 a clock, so it goes
    // in over the next four mclk cycles, long before the next burst's data.
    // Index {half, burst, k}: the half is the line's parity, m_addr[9].
    reg [127:0] fbw_hold = 128'd0;
    reg [2:0]   fbw_n = 3'd0;
    reg [8:0]   fbw_i = 9'd0;
    always @(posedge mclk) begin
        if (e == E_RD && m_rd_valid && !testing && op == OP_FILL && m_fb) begin
            fbw_hold <= m_rd_data;
            fbw_n    <= 3'd4;
            fbw_i    <= {m_addr[9], m_addr[8:3], 2'b00};
        end else if (fbw_n != 3'd0) begin
            fbw_hold <= fbw_hold >> 32;
            fbw_n    <= fbw_n - 3'd1;
            fbw_i    <= fbw_i + 9'd1;
        end
        if (fbw_n != 3'd0) fbline[fbw_i] <= fbw_hold[31:0];
    end

    wire [127:0] m_wr_data = testing ? t_want : {8{m_wd}};

    // =========================================================================
    // Gowin DDR3 Memory Interface IP (Native Interface, GW2A-18C)
    // =========================================================================
    DDR3_Memory_Interface_Top u_ddr3 (
        .clk(clk27),
        .memory_clk(ddr_memory_clk),
        .pll_lock(ddr_lock),
        .rst_n(ip_rst_n),
        .app_burst_number(6'd0),             // 1 burst per command (BL8 = 8 words = 128 bits)
        .clk_out(mclk),
        .ddr_rst(),
        .init_calib_complete(m_calib),
        .cmd_ready(m_cmd_ready),
        .cmd(m_wr ? 3'd0 : 3'd1),
        .cmd_en(m_cmd_en),
        .addr(`DDR3_IP_ADDR(m_addr)),
        .wr_data_rdy(m_wr_rdy),
        .wr_data(m_wr_data),
        .wr_data_en(m_cmd_en && m_wr),
        .wr_data_end(m_cmd_en && m_wr),
        .wr_data_mask(m_mask),
        .rd_data(m_rd_data),
        .rd_data_valid(m_rd_valid),
        .rd_data_end(),
        .sr_req(1'b0), .ref_req(1'b0), .sr_ack(), .ref_ack(), .burst(1'b1),
        .O_ddr_addr(DDR3_A),
        .O_ddr_ba(DDR3_BA),
        .O_ddr_cs_n(DDR3_nCS),
        .O_ddr_ras_n(DDR3_nRAS),
        .O_ddr_cas_n(DDR3_nCAS),
        .O_ddr_we_n(DDR3_nWE),
        .O_ddr_clk(DDR3_CK),
        .O_ddr_clk_n(DDR3_CK_n),
        .O_ddr_cke(DDR3_CKE),
        .O_ddr_odt(DDR3_ODT),
        .O_ddr_reset_n(DDR3_nRESET),
        .O_ddr_dqm(DDR3_DM),
        .IO_ddr_dq(DDR3_DQ),
        .IO_ddr_dqs(DDR3_DQS),
        .IO_ddr_dqs_n(DDR3_DQS_n)
    );

    assign diag = {8'hD3, 3'd0, ddr_fault, m_calib, init_done, tst,
                   init_done ? {e, open, op, m_cmd_ready, m_wr_rdy, 1'b1,
                                op_busy, kind, dsk_pend, fill_pend, cpu_wr_pend, cpu_rd_pend}
                             : tval};

endmodule
`default_nettype wire
