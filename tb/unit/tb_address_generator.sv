

`timescale 1ns/1ps
`default_nettype none
module tb_address_generator;
    int errors = 0;
    `include "tb_util.svh"

    localparam int WA_W = 10, IA_W = 11, DIM_W = 16, NT = 240;

    logic             clk = 0, rst = 1, ce = 1, start = 0;
    logic [DIM_W-1:0] k_len = 1, slot_len = 1, i_stride = 0;
    logic [WA_W-1:0]  w_base = 0;
    logic [IA_W-1:0]  i_base = 0;
    logic             ready, active, rd_en, s_valid, s_first, s_last;
    logic [WA_W-1:0]  w_addr;
    logic [IA_W-1:0]  i_addr;

    always #5 clk = ~clk;

    address_generator #(.WA_W(WA_W), .IA_W(IA_W), .DIM_W(DIM_W)) dut (
        .clk(clk), .rst(rst), .ce(ce), .start(start), .k_len(k_len), .slot_len(slot_len),
        .w_base(w_base), .i_base(i_base), .i_stride(i_stride), .ready(ready), .active(active),
        .rd_en(rd_en), .w_addr(w_addr), .i_addr(i_addr), .s_valid(s_valid), .s_first(s_first), .s_last(s_last));

    int t_k    [0:NT-1];
    int t_slot [0:NT-1];
    int t_wb   [0:NT-1];
    int t_ib   [0:NT-1];
    int t_st   [0:NT-1];
    int t_gap  [0:NT-1];
    int t_first[0:NT-1];

    int  rt = 0, rk = 0, ce_cycle = 0, n_reads = 0, n_flag = 0;
    logic pend_v = 0, pend_f = 0, pend_l = 0;
    logic monitor_on = 0;
    int  exp_w, exp_i;

    always @(posedge clk) begin
        if (monitor_on && !rst && ce) begin
            ce_cycle = ce_cycle + 1;

            checks = checks + 1;
            if (s_valid !== pend_v || (pend_v && (s_first !== pend_f || s_last !== pend_l))) begin
                fail("stream flags not aligned with the previous read request");
            end
            if (s_valid) n_flag = n_flag + 1;
            pend_v = rd_en;
            if (rd_en) begin
                n_reads = n_reads + 1;
                exp_w = (t_wb[rt] + rk) % (1 << WA_W);
                exp_i = (t_ib[rt] + rk * t_st[rt]) % (1 << IA_W);
                checks = checks + 1;
                if (w_addr != exp_w[WA_W-1:0] || i_addr != exp_i[IA_W-1:0]) begin
                    errors = errors + 1;
                    if (errors < 10)
                        $display("FAIL tile %0d beat %0d: w=%0d i=%0d expected w=%0d i=%0d",
                                 rt, rk, w_addr, i_addr, exp_w, exp_i);
                end
                pend_f = (rk == 0);
                pend_l = (rk == t_k[rt] - 1);
                if (rk == 0) t_first[rt] = ce_cycle;
                rk = rk + 1;
                if (rk == t_k[rt]) begin
                    rk = 0;
                    rt = rt + 1;
                end
            end
        end
    end

    int  t, r, phase, g, base_t, total_beats, intervals_checked;
    logic acc_now, accepted;

    task automatic run_tiles(input int first_t, input int last_t, input logic rand_ce);
        int tt;
        for (tt = first_t; tt <= last_t; tt++) begin
            rnd_range(1, 40, r);        t_k[tt]  = r;
            if (tt % 17 == 3) t_k[tt] = 1;
            rnd_range(0, 5, r);         t_slot[tt] = t_k[tt] + r;
            rnd_range(0, (1 << WA_W) - 1, r); t_wb[tt] = r;
            rnd_range(0, (1 << IA_W) - 1, r); t_ib[tt] = r;
            rnd_range(0, 300, r);       t_st[tt] = r;
            rnd_range(0, 3, r);         t_gap[tt] = (r == 0) ? 1 + (tt % 4) : 0;

            start = 0;
            for (g = 0; g < t_gap[tt]; g++) begin @(posedge clk); #1; end
            k_len = t_k[tt]; slot_len = t_slot[tt];
            w_base = t_wb[tt]; i_base = t_ib[tt]; i_stride = t_st[tt];
            start = 1;
            accepted = 0;
            while (!accepted) begin
                if (rand_ce) begin rnd_range(0, 3, r); ce = (r != 0); end
                acc_now = ready && ce;
                @(posedge clk); #1;
                accepted = acc_now;
            end
            ce = 1;
        end
        start = 0;

        while (active) begin @(posedge clk); #1; end
        repeat (3) @(posedge clk); #1;
    endtask

    initial begin
        rng_seed(32'hA6E0_0001);
        repeat (3) @(posedge clk); #1;
        chk(ready && !rd_en && !s_valid && !active, "reset values");
        rst = 0;
        @(posedge clk); #1;
        chk(ready && !rd_en && !s_valid && !active, "idle after reset");
        monitor_on = 1;

        for (phase = 0; phase < 2; phase++) begin
            base_t = phase * (NT / 2);
            run_tiles(base_t, base_t + NT / 2 - 1, phase == 1);
            chk(rt == base_t + NT / 2 && rk == 0, "every beat of every tile was read");
            chk(ready && !active && !s_valid, "idle after drain");
            $display("CHECK phase %0d (%s): %0d tiles, %0d reads, %0d stream beats", phase,
                     phase ? "random ce" : "ce=1", NT / 2, n_reads, n_flag);
        end

        total_beats = 0;
        for (t = 0; t < NT; t++) total_beats = total_beats + t_k[t];
        chk(n_reads == total_beats, "number of reads equals sum of K");
        chk(n_flag == total_beats, "number of stream beats equals sum of K");

        intervals_checked = 0;
        for (t = 0; t < NT - 1; t++) begin
            if (t != NT / 2 - 1 && t_gap[t + 1] == 0) begin
                intervals_checked = intervals_checked + 1;
                checks = checks + 1;
                if (t_first[t + 1] - t_first[t] != t_slot[t]) begin
                    errors = errors + 1;
                    if (errors < 10) $display("FAIL interval tile %0d->%0d = %0d, slot %0d", t, t + 1,
                                              t_first[t + 1] - t_first[t], t_slot[t]);
                end
            end
        end
        $display("CHECK back-to-back issue interval == slot_len for %0d tile pairs", intervals_checked);

        monitor_on = 0;
        k_len = 30; slot_len = 30; w_base = 5; i_base = 7; i_stride = 2; start = 1;
        @(posedge clk); #1 start = 0;
        repeat (5) @(posedge clk); #1;
        chk(rd_en && active, "tile running before reset");
        rst = 1;
        @(posedge clk); #1;
        chk(!rd_en && !s_valid && !active && ready, "reset clears a running tile");
        rst = 0;
        @(posedge clk); #1;
        chk(!rd_en && !s_valid && !active, "stays idle after reset");

        finish_test("tb_address_generator");
    end

    always @(posedge clk) begin
        if (!rst) begin
            assert (!(rd_en && !ce)) else fail("rd_en asserted while ce=0");
            assert (!(s_first && !s_valid)) else fail("s_first without s_valid");
            assert (!(s_last && !s_valid)) else fail("s_last without s_valid");
        end
    end
endmodule
`default_nettype wire
