

`timescale 1ns/1ps
`default_nettype none
module tb_infrastructure;
    int errors = 0;
    `include "tb_util.svh"

    logic clk = 0;
    always #5 clk = ~clk;
    int r, i, j, n;

    logic rst_n_in = 0, soft_rst = 0, rst_sys, rst_core;
    reset_controller #(.SYNC_STAGES(2), .HOLD_CYCLES(4)) u_rst (
        .clk(clk), .rst_n_in(rst_n_in), .soft_rst(soft_rst), .rst_sys(rst_sys), .rst_core(rst_core));

    task automatic test_reset();
        int cyc;
        repeat (5) @(posedge clk); #1;
        chk(rst_sys && rst_core, "A reset asserted while rst_n low");
        rst_n_in = 1;
        cyc = 0;
        while (rst_sys && cyc < 50) begin @(posedge clk); #1; cyc = cyc + 1; end

        chk(cyc == 7, "A rst_sys released 7 cycles after rst_n (2 sync + 4 hold + 1)");
        chk(!rst_core, "A rst_core released with rst_sys");

        soft_rst = 1; @(posedge clk); #1 soft_rst = 0;
        cyc = 0;
        while (rst_core && cyc < 50) begin
            chk(!rst_sys, "A soft reset does not reset the register file");
            @(posedge clk); #1; cyc = cyc + 1;
        end
        chk(cyc == 4, "A soft reset lasts HOLD_CYCLES cycles");

        rst_n_in = 0;
        repeat (3) @(posedge clk); #1;
        chk(rst_sys && rst_core, "A external reset re-asserts after the synchroniser");
        rst_n_in = 1;
        repeat (10) @(posedge clk); #1;
        chk(!rst_sys && !rst_core, "A released again");
    endtask

    logic pc_rst = 1, pc_ce = 1, pc_clr = 0, pc_en = 0;
    logic [4:0]  pc_inc = 0;
    logic [11:0] pc_count;
    logic        pc_ovf;
    performance_counter #(.WIDTH(12), .INC_W(5)) u_pc (
        .clk(clk), .rst(pc_rst), .ce(pc_ce), .clr(pc_clr), .en(pc_en), .inc(pc_inc),
        .count(pc_count), .ovf(pc_ovf));

    task automatic test_perf();
        int model, mo;
        repeat (2) @(posedge clk); #1 pc_rst = 0;
        chk(pc_count == 0 && !pc_ovf, "B reset value");
        model = 0; mo = 0;
        for (i = 0; i < 2000; i++) begin
            rnd_range(0, 31, r); pc_inc = r;
            rnd_range(0, 3, r);  pc_en = (r != 0);
            rnd_range(0, 4, r);  pc_ce = (r != 0);
            rnd_range(0, 400, r); pc_clr = (r == 0);
            @(posedge clk); #1;
            if (pc_clr) begin model = 0; mo = 0; end
            else if (pc_ce && pc_en) begin
                model = model + pc_inc;
                if (model > 4095) begin model = 4095; mo = 1; end
            end
            checks = checks + 1;
            if (pc_count != model || pc_ovf != mo) begin
                errors = errors + 1;
                if (errors < 10) $display("FAIL perf counter cycle %0d: %0d/%0d ovf %0d/%0d", i, pc_count, model, pc_ovf, mo);
            end
        end
        pc_ce = 1; pc_en = 1; pc_clr = 1; pc_inc = 31;
        @(posedge clk); #1;
        chk(pc_count == 0, "B clear has priority over increment");
        pc_clr = 0;
        $display("CHECK B performance counter: 2000 random cycles vs model");
    endtask

    logic f_rst = 1, f_ce = 1, f_push = 0, f_pop = 0;
    logic [15:0] f_din = 0, f_dout;
    logic f_empty, f_full, f_ovf, f_unf;
    sync_fifo #(.WIDTH(16), .DEPTH(8)) u_fifo (
        .clk(clk), .rst(f_rst), .ce(f_ce), .push(f_push), .din(f_din), .pop(f_pop), .dout(f_dout),
        .empty(f_empty), .full(f_full), .overflow(f_ovf), .underflow(f_unf));

    logic [15:0] q [0:7];
    int qh, qt, qn, npush, npop;
    task automatic test_fifo();
        repeat (2) @(posedge clk); #1 f_rst = 0;
        chk(f_empty && !f_full && !f_ovf && !f_unf, "C reset state");
        qh = 0; qt = 0; qn = 0; npush = 0; npop = 0;
        for (i = 0; i < 3000; i++) begin
            rnd_range(0, 1, r); f_push = r && (qn < 8);
            rnd_range(0, 2, r); f_pop  = (r == 0) && (qn > 0);
            if (i > 1500) begin rnd_range(0, 3, r); f_pop = (r == 0) && (qn > 0); end
            rnd_range(0, 5, r); f_ce = (r != 0);
            rnd32(f_din[15:0] );
            chk(f_empty == (qn == 0) && f_full == (qn == 8), "C empty/full flags");
            if (qn > 0) chk(f_dout == q[qh], "C head data (first-word fall-through)");
            @(posedge clk); #1;
            if (f_ce) begin
                if (f_pop)  begin qh = (qh + 1) % 8; qn = qn - 1; npop = npop + 1; end
                if (f_push) begin q[qt] = f_din; qt = (qt + 1) % 8; qn = qn + 1; npush = npush + 1; end
            end
        end
        chk(!f_ovf && !f_unf, "C no spurious overflow/underflow");

        f_ce = 1; f_pop = 0; f_push = 1;
        while (!f_full) begin @(posedge clk); #1; end
        @(posedge clk); #1;
        chk(f_ovf, "C overflow flag on push while full");
        f_push = 0; f_pop = 1;
        while (!f_empty) begin @(posedge clk); #1; end
        @(posedge clk); #1;
        chk(f_unf, "C underflow flag on pop while empty");
        f_pop = 0;
        repeat (3) @(posedge clk); #1;
        chk(f_ovf && f_unf, "C overflow/underflow are sticky");
        $display("CHECK C sync_fifo: %0d pushes, %0d pops checked against a reference queue", npush, npop);
    endtask

    localparam int AC = 4;
    logic a_rst = 1, a_ce = 1, a_en = 1, a_valid = 0, a_done = 0;
    logic [15:0] a_o = 0;
    logic [AC*8-1:0] a_data = 0;
    logic [10:0] a_addr = 0, a_wr_addr;
    logic a_wr_en;
    logic [AC*8-1:0] a_wr_data;
    argmax_unit #(.COLS(AC), .DATA_W(8), .DIM_W(16), .OA_W(11)) u_am (
        .clk(clk), .rst(a_rst), .ce(a_ce), .enable(a_en), .in_valid(a_valid), .in_o(a_o), .in_data(a_data),
        .in_done(a_done), .in_addr(a_addr), .wr_en(a_wr_en), .wr_addr(a_wr_addr), .wr_data(a_wr_data));

    int best_v [0:AC-1];
    int best_i [0:AC-1];
    int writes, m, t, v, pad;
    task automatic test_argmax();
        repeat (2) @(posedge clk); #1 a_rst = 0;
        chk(!a_wr_en, "D no write after reset");
        writes = 0;
        for (t = 0; t < 300; t++) begin
            rnd_range(1, 20, m);
            rnd_range(0, 1, pad);
            for (i = 0; i < m + pad; i++) begin
                a_o = i;
                a_valid = (i < m);
                a_done = (i == m + pad - 1);
                a_addr = t;
                for (j = 0; j < AC; j++) begin
                    rnd_range(0, 9, r);
                    if (r == 0)      v = 127;
                    else if (r == 1) v = -128;
                    else if (r < 5)  v = (t % 7) - 3;
                    else begin rnd_range(-128, 127, v); end
                    a_data[j*8 +: 8] = v;
                    if (i < m && (i == 0 || v > best_v[j])) begin best_v[j] = v; best_i[j] = i; end
                end
                @(posedge clk); #1;
                chk(!a_wr_en || i == m + pad - 1, "D no class write in the middle of a tile");
            end
            a_valid = 0; a_done = 0;
            chk(a_wr_en && a_wr_addr == t[10:0], "D one class write after the last row");
            for (j = 0; j < AC; j++) begin
                checks = checks + 1;
                if (a_wr_data[j*8 +: 8] != best_i[j]) begin
                    errors = errors + 1;
                    if (errors < 10) $display("FAIL argmax tile %0d lane %0d: %0d expected %0d", t, j,
                                              a_wr_data[j*8 +: 8], best_i[j]);
                end
            end
            writes = writes + 1;
        end
        @(posedge clk); #1;
        chk(!a_wr_en, "D write is a single cycle");
        $display("CHECK D argmax_unit: %0d batch tiles (ties, extremes, padding rows)", writes);
    endtask

    initial begin
        rng_seed(32'h1BF0_0042);
        test_reset();
        test_perf();
        test_fifo();
        test_argmax();
        finish_test("tb_infrastructure");
    end
endmodule
`default_nettype wire
