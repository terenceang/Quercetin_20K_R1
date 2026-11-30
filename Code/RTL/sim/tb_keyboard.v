// tb_keyboard: Acceptance test for Apple //e Web Keyboard input.
// Boots real Apple //e ROM to BASIC prompt, types "Hello World\r" via the
// apple2e_TP20K input packet protocol (0xFE <code> <buttons>),
// and verifies that Applesoft echoes "HELLO WORLD", executes it,
// and outputs "?SYNTAX ERROR".
`timescale 1ps / 1ps

module tb_keyboard;
    reg clk = 1'b0;
    always #4365 clk = ~clk;                 // 114.545 MHz

    reg  rst = 1'b1, cpu_run = 1'b0;
    reg  [1:0] speed;
    wire [15:0] a;
    wire [7:0]  d, d_out;
    wire        d_oe, rwb, phi2, resb;
    wire        m_go, m_we;
    wire [25:0] m_addr;
    wire [7:0]  m_wdata;
    reg         m_busy = 1'b0;
    reg  [7:0]  m_rdata = 8'h00;

    reg         key_stb = 1'b0;
    reg  [7:0]  key_byte = 8'h00;
    wire        kbd_strobe_out;
    wire [7:0]  kbd_data_out;
    wire        akd_out;

    // U11: the CPU-only main ranges and the language card (phase S2)
    wire        sram_ce, sram_oe, sram_we, sram_a12, sram_a16;

    a2_bus dut (
        // Super Serial Card (slot 1): not exercised by this bench
        .ssc_rx_push(1'b0), .ssc_rx_data(8'h00), .ssc_rx_full(),
        .ssc_dcd(1'b0), .ssc_dsr(1'b0), .ssc_attn_ack(1'b0),
        .ssc_win_load(1'b0), .ssc_win_idx(5'd0), .ssc_win_data(), .ssc_win_count(),
        .ssc_status(), .ssc_cmd(), .ssc_ctrl(), .ssc_tx_empty(), .ssc_attn(),
        .hold_cpu(1'b0), .splash_we(1'b0), .splash_addr(16'd0), .splash_data(8'd0),
        .clk(clk), .rst(rst), .cpu_run(cpu_run), .speed(speed),
        .a_in(a), .d_in(d), .d_out(d_out), .d_oe(d_oe), .rwb(rwb),
        .phi2(phi2), .resb(resb),
        // no SoftCard in this bench: the bus's Z80 side is idle
        .sc_hit(),
        .z80_master(1'b0), .z80_req(1'b0), .z80_addr(16'h0000),
        .z80_we(1'b0), .z80_wdata(8'h00), .z80_ack(), .z80_rdata(),
        // debugger idle: the debug master never asserts in this bench
        .dbg_master(1'b0), .dbg_req(1'b0), .dbg_addr(16'h0000),
        .dbg_we(1'b0), .dbg_wdata(8'h00), .dbg_aux(1'b0),
        .dbg_tramp_sel(1'b0), .dbg_tramp_byte(8'h00), .dbg_go(1'b0),
        .dbg_phi2(), .dbg_ack(), .dbg_rdata(),
        .dbg_cmp_stb(), .dbg_a(), .dbg_rwb(),
        .key_stb(key_stb), .key_byte(key_byte),
        .kbd_strobe_out(kbd_strobe_out), .kbd_data_out(kbd_data_out), .akd_out(akd_out),
        .vclk(clk), .vaddr(16'h0400), .vdata(),
        .m_go(m_go), .m_we(m_we), .m_addr(m_addr), .m_wdata(m_wdata),
        .m_busy(m_busy), .m_rdata(m_rdata),
        .text_mode(), .mixed_mode(), .page2(), .hires_mode(), .col80(),
        .altchar(), .dhires(), .store80(), .spkr(),
        .hd_present(2'b00), .hd_size0(16'd0), .hd_size1(16'd0),
        .hd_go(), .hd_addr(), .hd_we(), .hd_be(), .hd_wdata(),
        .hd_rdata(16'd0), .hd_ack(1'b0),
        .hd_wb_go(), .hd_wb_drv(), .hd_wb_blk(),
        .hd_rb_go(), .hd_rb_ok(1'b0), .hd_sd_busy(1'b0), .hd_port_busy(1'b0),
        .dsk_go(), .dsk_addr(), .dsk_we(), .dsk_wdata(),
        .dsk_rdata(16'd0), .dsk_ack(1'b0),
        .dsk_fl_wr(), .dsk_fl_wr_drv(), .dsk_fl_wr_blk(),
        .dsk_up_go(1'b0), .dsk_up_drv(1'b0), .dsk_up_addr(20'd0),
        .dsk_up_data(8'd0), .dsk_up_last(1'b0), .dsk_up_ro(1'b0),
        .dsk_up_bad(1'b0), .dsk_up_busy(), .dsk_up_done(), .dsk_head(),
        .sram_ce(sram_ce), .sram_oe(sram_oe), .sram_we(sram_we),
        .sram_a12(sram_a12), .sram_a16(sram_a16)
    );
    assign d = d_oe ? d_out : 8'bz;

    sram_model u_sram (
        .a(a), .d(d), .ce_n(sram_ce), .oe_n(sram_oe), .we_n(sram_we),
        .a12(sram_a12), .a16(sram_a16)
    );

    // ---------------------------------------------------------- W65C02S
    wire [15:0] ab;
    wire [7:0]  dout;
    wire        we;
    reg  [7:0]  di_q = 8'h00, do_q = 8'h00;
    reg  [15:0] ab_q = 16'h0000;
    reg         we_q = 1'b0, core_clk = 1'b0;
    cpu_65c02 cpu (
        .clk(core_clk), .reset(~resb), .AB(ab), .DI(di_q), .DO(dout), .WE(we),
        .IRQ(1'b0), .NMI(1'b0), .RDY(1'b1), .SYNC(),
        .debug_a(), .debug_x(), .debug_y(), .debug_s(), .debug_p(), .debug_pc(), .debug_ir()
    );
    initial begin cpu.AXYS[0] = 8'h00; cpu.AXYS[1] = 8'hFF; cpu.AXYS[2] = 8'h00; cpu.AXYS[3] = 8'h00; end
    reg [15:0] a_pin = 16'h0000;
    reg        rw_pin = 1'b1;
    reg        cpu_drv = 1'b0;
    always @(negedge phi2) begin
        di_q = d;
        #1 begin ab_q = ab; we_q = we && resb; do_q = dout; end
        #1 core_clk = 1'b1;
        #1 core_clk = 1'b0;
    end
    always @(negedge phi2) begin
        #10000 cpu_drv <= 1'b0;
        #30000 begin a_pin <= ab_q; rw_pin <= ~we_q; end
    end
    always @(posedge phi2) #40000 cpu_drv <= !rw_pin;
    assign a   = a_pin;
    assign rwb = rw_pin;
    assign d   = cpu_drv ? do_q : 8'bz;

    reg trace_after_return = 1'b0;
    integer trace_cycles = 0;
    always @(posedge core_clk) begin
        if (trace_after_return && trace_cycles < 100) begin
            trace_cycles <= trace_cycles + 1;
            $display("TRACE: pc=%h a=%h %s d=%h we=%b", cpu.debug_pc, a, rwb ? "R" : "W", d, we_q);
        end
    end

    always @(negedge phi2) begin
        if (resb && (a == 16'hC000 || a == 16'hC010)) begin
            $display("BUS IO: a=%h %s d=%h pc=%h (kbd_stb=%b akd=%b time=%0t)", a, rwb ? "R" : "W", d, cpu.debug_pc, kbd_strobe_out, akd_out, $time);
        end
    end

    // ------------------------------------------------------ DDR3 model
    reg [7:0] xm [0:131071];
    integer i, lat = 35, m_cnt = 0;
    initial for (i = 0; i < 131072; i = i + 1) xm[i] = 8'h00;
    always @(posedge clk)
        if (m_go) begin
            m_busy <= 1'b1;
            m_cnt  <= lat;
        end else if (m_busy) begin
            if (m_cnt == 0) begin
                m_busy <= 1'b0;
                if (m_we) xm[m_addr] <= m_wdata;
                else      m_rdata <= xm[m_addr];
            end else
                m_cnt <= m_cnt - 1;
        end

    // Text page 1 address mapping
    function [15:0] row_addr(input integer r);
        row_addr = 16'h0400 + (r % 8) * 128 + (r / 8) * 40;
    endfunction

    // Phase S2: the text window is in block RAM at a compacted index.  Keep in
    // step with src/a2_bus.v (mem_idx).
    function [14:0] mem_idx;
        input [15:0] a;
        mem_idx = (a[15:13] == 3'b001 || a[15:13] == 3'b010)
                ? 15'd2048 + {1'b0, a[13:0] - 14'h2000}
                : {4'b0, a[10:0] - 11'h400};
    endfunction

    reg [8*40-1:0] line;
    integer r, c;
    reg [7:0] ch;
    task show_screen;
        begin
            for (r = 0; r < 24; r = r + 1) begin
                for (c = 0; c < 40; c = c + 1) begin
                    ch = dut.mem[mem_idx(row_addr(r) + c)] & 8'h7F;
                    if (ch < 8'h20) ch = ch + 8'h40;
                    line[8*(39-c) +: 8] = ch;
                end
                $display("|%s|", line);
            end
        end
    endtask

    // Send packet using 0xFE <code> <buttons> protocol
    task send_key_pkt(input [6:0] code, input [2:0] buttons);
        begin
            // 0xFE leader
            @(posedge clk);
            key_byte <= 8'hFE;
            key_stb  <= 1'b1;
            @(posedge clk);
            // code
            key_byte <= {1'b0, code};
            @(posedge clk);
            // buttons
            key_byte <= {5'b0, buttons};
            @(posedge clk);
            key_stb  <= 1'b0;

            // Wait for CPU to read $C000 and clear strobe at $C010
            while (kbd_strobe_out) @(posedge clk);
            // Inter-character delay (at 7.16 MHz, 10 us is ~70 cycles)
            #10000000; // 10 us
        end
    endtask

    // Send Keys Up: 0xFF 0x04
    task send_keys_up;
        begin
            @(posedge clk);
            key_byte <= 8'hFF;
            key_stb  <= 1'b1;
            @(posedge clk);
            key_byte <= 8'h04;
            @(posedge clk);
            key_stb  <= 1'b0;
            #1000000;
        end
    endtask

    integer elapsed_ms = 0;
    reg [8*9-1:0] top;
    reg booted = 1'b0;
    integer ci, ri;
    integer errors = 0;
    reg found_hello;
    reg found_syntax_error;
    reg [8*11-1:0] test_str;
    reg [8*13-1:0] err_str;

    initial begin
        speed = 2'd2; // 7.16 MHz turbo for fast sim
        #200000 rst = 1'b0;
        #1000000 cpu_run = 1'b1;

        // 1. Wait for boot to BASIC prompt
        while (elapsed_ms < 200 && !booted) begin
            #10000000000; // 10 ms
            elapsed_ms = elapsed_ms + 10;
            for (ci = 0; ci < 9; ci = ci + 1) top[8*(8-ci) +: 8] = dut.mem[mem_idx(row_addr(0) + 15 + ci)] & 8'h7F;
            if (top == "Apple //e") begin
                for (ri = 0; ri < 24; ri = ri + 1) begin
                    if ((dut.mem[mem_idx(row_addr(ri))] & 8'h7F) == "]") booted = 1'b1;
                end
            end
        end

        if (!booted) begin
            $display("FAIL: Did not reach BASIC prompt within timeout");
            show_screen;
            $finish;
        end

        $display("=== System Booted: Reached Apple //e Prompt ===");
        show_screen;

        // 2. Type "Hello World\r" using apple2e_TP20K protocol
        $display("=== Injecting Web Keyboard Input: 'Hello World\\r' ===");
        send_key_pkt(7'h48, 3'b000); // 'H'
        send_key_pkt(7'h65, 3'b000); // 'e'
        send_key_pkt(7'h6C, 3'b000); // 'l'
        send_key_pkt(7'h6C, 3'b000); // 'l'
        send_key_pkt(7'h6F, 3'b000); // 'o'
        send_key_pkt(7'h20, 3'b000); // ' '
        send_key_pkt(7'h57, 3'b000); // 'W'
        send_key_pkt(7'h6F, 3'b000); // 'o'
        send_key_pkt(7'h72, 3'b000); // 'r'
        send_key_pkt(7'h6C, 3'b000); // 'l'
        send_key_pkt(7'h64, 3'b000); // 'd'
        send_key_pkt(7'h0D, 3'b000); // Return
        trace_after_return = 1'b1;
        send_keys_up();

        // Allow CPU to execute Applesoft parser and print error message
        #30000000000; // 30 ms for Applesoft to parse line and print error

        $display("Current PC at end of wait: %h", cpu.debug_pc);
        $display("=== Screen After Typing 'Hello World' and Return ===");
        show_screen;

        // Check screen content
        found_hello = 1'b0;
        found_syntax_error = 1'b0;

        for (r = 0; r < 24; r = r + 1) begin
            for (c = 0; c <= 40 - 11; c = c + 1) begin
                for (ci = 0; ci < 11; ci = ci + 1)
                    test_str[8*(10-ci) +: 8] = dut.mem[mem_idx(row_addr(r) + c + ci)] & 8'h7F;
                if (test_str == "HELLO WORLD" || test_str == "Hello World")
                    found_hello = 1'b1;
            end
            for (c = 0; c <= 40 - 13; c = c + 1) begin
                for (ci = 0; ci < 13; ci = ci + 1)
                    err_str[8*(12-ci) +: 8] = dut.mem[mem_idx(row_addr(r) + c + ci)] & 8'h7F;
                if (err_str == "?SYNTAX ERROR")
                    found_syntax_error = 1'b1;
            end
        end

        if (!found_hello) begin
            $display("FAIL: 'HELLO WORLD' not echoed on screen");
            errors = errors + 1;
        end
        if (!found_syntax_error) begin
            $display("FAIL: '?SYNTAX ERROR' not found on screen");
            errors = errors + 1;
        end

        if (errors == 0) begin
            $display("PASS: Web keyboard typed 'Hello World' and received ?SYNTAX ERROR");
        end else begin
            $display("FAIL: %0d verification errors", errors);
        end
        $finish;
    end
endmodule
