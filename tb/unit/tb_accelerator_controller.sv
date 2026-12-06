

`timescale 1ns/1ps
`default_nettype none
module tb_accelerator_controller;
    int errors = 0;
    `include "tb_util.svh"

    localparam int ROWS = 4, COLS = 4, DATA_W = 8, DIM_W = 16, MULT_W = 16, SHIFT_W = 6, MAX_SHIFT = 47;
    localparam int IFM_DEPTH = 2048, WGT_DEPTH = 1024, BIAS_DEPTH = 64, OFM_DEPTH = 256;
    localparam int WA_W = 10, IA_W = 11, BA_W = 6, OA_W = 11;
    localparam int FDEPTH = 4, NCFG = 40;

    localparam logic [2:0] ST_IDLE = 3'd0, ST_CHECK = 3'd1, ST_RUN = 3'd2, ST_DRAIN = 3'd3, ST_DONE = 3'd4;

    logic clk = 0, rst = 1, ce = 1, start = 0, serial_mode = 0;
    logic [DIM_W-1:0]   cfg_m = 0, cfg_k = 0, cfg_nb = 0, cfg_ifm_base = 0, cfg_wgt_base = 0, cfg_bias_base = 0;
    logic [DIM_W-1:0]   cfg_out_base = 0, cfg_am_base = 0, cfg_slot_min = 0;
    logic [MULT_W-1:0]  cfg_mult = 0;
    logic [SHIFT_W-1:0] cfg_shift = 0;
    logic [DATA_W-1:0]  cfg_zp = 0, cfg_act_clip = 0;
    logic [1:0]         cfg_act_mode = 0;
    logic               cfg_bias_en = 0, cfg_dst_sel = 0, cfg_argmax_en = 0;

    logic [DIM_W-1:0]   a_m, a_nb;
    logic [BA_W-1:0]    a_bias_base;
    logic [MULT_W-1:0]  a_mult;
    logic [SHIFT_W-1:0] a_shift;
    logic [DATA_W-1:0]  a_zp, a_act_clip;
    logic [1:0]         a_act_mode;
    logic               a_bias_en, a_dst_sel, a_argmax_en;
    logic               ag_start, ag_ready, ag_active;
    logic [DIM_W-1:0]   ag_k_len, ag_slot_len, ag_i_stride;
    logic [WA_W-1:0]    ag_w_base;
    logic [IA_W-1:0]    ag_i_base;
    logic               desc_push, desc_last_otile;
    logic [DIM_W-1:0]   desc_o0;
    logic [OA_W-1:0]    desc_out_base, desc_am_addr;
    logic               desc_full, desc_empty, array_busy, pp_busy, internal_err = 0;
    logic               busy, done_evt, err_evt, tile_evt, stall_evt;
    logic [3:0]         err_code;
    logic [2:0]         state_o;

    logic               rd_en, s_valid, s_first, s_last;
    logic [WA_W-1:0]    w_addr;
    logic [IA_W-1:0]    i_addr;

    always #5 clk = ~clk;

    accelerator_controller #(
        .ROWS(ROWS), .COLS(COLS), .DATA_W(DATA_W), .DIM_W(DIM_W), .MULT_W(MULT_W), .SHIFT_W(SHIFT_W),
        .MAX_SHIFT(MAX_SHIFT), .IFM_DEPTH(IFM_DEPTH), .WGT_DEPTH(WGT_DEPTH), .BIAS_DEPTH(BIAS_DEPTH),
        .OFM_DEPTH(OFM_DEPTH), .WA_W(WA_W), .IA_W(IA_W), .BA_W(BA_W), .OA_W(OA_W)
    ) dut (
        .clk(clk), .rst(rst), .ce(ce), .start(start), .serial_mode(serial_mode),
        .cfg_m(cfg_m), .cfg_k(cfg_k), .cfg_nb(cfg_nb), .cfg_ifm_base(cfg_ifm_base), .cfg_wgt_base(cfg_wgt_base),
        .cfg_bias_base(cfg_bias_base), .cfg_out_base(cfg_out_base), .cfg_am_base(cfg_am_base),
        .cfg_mult(cfg_mult), .cfg_shift(cfg_shift), .cfg_zp(cfg_zp), .cfg_act_mode(cfg_act_mode),
        .cfg_act_clip(cfg_act_clip), .cfg_bias_en(cfg_bias_en), .cfg_dst_sel(cfg_dst_sel),
        .cfg_argmax_en(cfg_argmax_en), .cfg_slot_min(cfg_slot_min),
        .a_m(a_m), .a_nb(a_nb), .a_bias_base(a_bias_base), .a_mult(a_mult), .a_shift(a_shift), .a_zp(a_zp),
        .a_act_mode(a_act_mode), .a_act_clip(a_act_clip), .a_bias_en(a_bias_en), .a_dst_sel(a_dst_sel),
        .a_argmax_en(a_argmax_en),
        .ag_start(ag_start), .ag_k_len(ag_k_len), .ag_slot_len(ag_slot_len), .ag_w_base(ag_w_base),
        .ag_i_base(ag_i_base), .ag_i_stride(ag_i_stride), .ag_ready(ag_ready), .ag_active(ag_active),
        .desc_push(desc_push), .desc_o0(desc_o0), .desc_out_base(desc_out_base), .desc_am_addr(desc_am_addr),
        .desc_last_otile(desc_last_otile), .desc_full(desc_full), .desc_empty(desc_empty),
        .array_busy(array_busy), .pp_busy(pp_busy), .internal_err(internal_err),
        .busy(busy), .done_evt(done_evt), .err_evt(err_evt), .err_code(err_code), .tile_evt(tile_evt),
        .stall_evt(stall_evt), .state_o(state_o));

    address_generator #(.WA_W(WA_W), .IA_W(IA_W), .DIM_W(DIM_W)) u_ag (
        .clk(clk), .rst(rst), .ce(ce), .start(ag_start), .k_len(ag_k_len), .slot_len(ag_slot_len),
        .w_base(ag_w_base), .i_base(ag_i_base), .i_stride(ag_i_stride), .ready(ag_ready), .active(ag_active),
        .rd_en(rd_en), .w_addr(w_addr), .i_addr(i_addr), .s_valid(s_valid), .s_first(s_first), .s_last(s_last));

    int fcount = 0;
    logic pop_now;
    assign desc_full  = (fcount == FDEPTH);
    assign desc_empty = (fcount == 0);
    assign pp_busy    = (fcount != 0);
    assign array_busy = 1'b0;
    int pr, fnext;

    always @(posedge clk) begin
        if (rst) fcount <= 0;
        else if (ce) begin
            rnd_range(0, 2, pr);
            pop_now = (fcount > 0) && (pr == 0);
            fnext = fcount + (desc_push ? 1 : 0) - (pop_now ? 1 : 0);
            if (fnext > FDEPTH) fail("descriptor FIFO overflow (push while full)");
            fcount <= fnext;
        end
    end

    int e_m, e_k, e_nb, e_ifm, e_wgt, e_out, e_am, e_slotmin, e_am_en, e_serial, e_otiles, e_slot;
    int x_b, x_ot, n_tiles, n_done, n_err, last_err, last_issue_cyc, min_gap, ce_cyc, chk_len, tiles_exp;
    logic [2:0] prev_state = ST_IDLE;
    int  ew, ei, eo, ea;

    always @(posedge clk) begin
        if (!rst && ce) begin
            ce_cyc = ce_cyc + 1;

            checks = checks + 1;
            case (prev_state)
                ST_IDLE:  if (!(state_o == ST_IDLE || state_o == ST_CHECK)) fail("illegal transition from IDLE");
                ST_CHECK: if (!(state_o == ST_CHECK || state_o == ST_RUN || state_o == ST_IDLE)) fail("illegal transition from CHECK");
                ST_RUN:   if (!(state_o == ST_RUN || state_o == ST_DRAIN)) fail("illegal transition from RUN");
                ST_DRAIN: if (!(state_o == ST_DRAIN || state_o == ST_DONE)) fail("illegal transition from DRAIN");
                ST_DONE:  if (state_o != ST_IDLE) fail("illegal transition from DONE");
                default:  fail("illegal state encoding");
            endcase
            if (state_o == ST_CHECK) chk_len = chk_len + 1;
            prev_state = state_o;
            chk(busy == (state_o != ST_IDLE), "busy == (state != IDLE)");
            chk(ag_start == desc_push && tile_evt == desc_push, "ag_start/desc_push/tile_evt identical");
            if (done_evt) n_done = n_done + 1;
            if (err_evt) begin n_err = n_err + 1; last_err = err_code; end

            if (desc_push) begin
                ew = (e_wgt + x_ot * e_k) % (1 << WA_W);
                ei = (e_ifm + x_b) % (1 << IA_W);
                eo = (e_out + x_ot * ROWS * e_nb + x_b) % (1 << OA_W);
                ea = (e_am + x_b) % (1 << OA_W);
                checks = checks + 1;
                if (ag_w_base != ew[WA_W-1:0] || ag_i_base != ei[IA_W-1:0] || ag_i_stride != e_nb ||
                    ag_k_len != e_k || ag_slot_len != e_slot || desc_o0 != x_ot * ROWS ||
                    desc_out_base != eo[OA_W-1:0] || desc_am_addr != ea[OA_W-1:0] ||
                    desc_last_otile != (x_ot == e_otiles - 1)) begin
                    errors = errors + 1;
                    if (errors < 10)
                        $display("FAIL tile b=%0d ot=%0d: w=%0d/%0d i=%0d/%0d out=%0d/%0d am=%0d/%0d slot=%0d/%0d o0=%0d last=%0d",
                                 x_b, x_ot, ag_w_base, ew, ag_i_base, ei, desc_out_base, eo, desc_am_addr, ea,
                                 ag_slot_len, e_slot, desc_o0, desc_last_otile);
                end
                if (e_serial) chk(!ag_active && fcount == 0, "SERIAL mode issued into a non-empty pipeline");
                if (n_tiles > 0 && ce_cyc - last_issue_cyc < min_gap) min_gap = ce_cyc - last_issue_cyc;
                last_issue_cyc = ce_cyc;
                n_tiles = n_tiles + 1;
                x_ot = x_ot + 1;
                if (x_ot == e_otiles) begin x_ot = 0; x_b = x_b + 1; end
            end
        end
    end

    int r, i, c, rnd_ce_on, ok_cnt;

    task automatic tick();
        if (rnd_ce_on) begin rnd_range(0, 3, r); ce = (r != 0); end else ce = 1;
        @(posedge clk); #1;
    endtask

    task automatic clear_stats();
        n_tiles = 0; n_done = 0; n_err = 0; last_err = 0; chk_len = 0; x_b = 0; x_ot = 0;
        min_gap = 1 << 30; last_issue_cyc = 0;
    endtask

    task automatic latch_ref();
        e_m = cfg_m; e_k = cfg_k; e_nb = cfg_nb; e_ifm = cfg_ifm_base; e_wgt = cfg_wgt_base;
        e_out = cfg_out_base; e_am = cfg_am_base; e_slotmin = cfg_slot_min; e_am_en = cfg_argmax_en;
        e_serial = serial_mode;
        e_otiles = (e_m + ROWS - 1) / ROWS;
        e_slot = e_k;
        if (e_slot < COLS) e_slot = COLS;
        if (e_slot < ROWS + e_am_en) e_slot = ROWS + e_am_en;
        if (e_slot < e_slotmin) e_slot = e_slotmin;
        tiles_exp = e_otiles * e_nb;
    endtask

    task automatic pulse_start();
        start = 1;
        ce = 1;
        @(posedge clk); #1;
        start = 0;
    endtask

    task automatic scramble_cfg();

        cfg_m = 16'hFFFF; cfg_k = 16'h0; cfg_nb = 16'h7; cfg_ifm_base = 16'h123; cfg_wgt_base = 16'h3;
        cfg_out_base = 16'h55; cfg_am_base = 16'h9; cfg_slot_min = 16'h1; cfg_argmax_en = ~cfg_argmax_en;
        serial_mode = ~serial_mode;
    endtask

    task automatic wait_idle(input int limit);
        int n;
        n = 0;
        while (state_o != ST_IDLE && n < limit) begin tick(); n = n + 1; end

        ce = 1; @(posedge clk); #1;
        chk(state_o == ST_IDLE, "controller returned to IDLE");
    endtask

    task automatic random_legal_cfg();
        int otl;
        rnd_range(1, 40, r);  cfg_m = r;
        rnd_range(1, 64, r);  cfg_k = r;
        rnd_range(1, 20, r);  cfg_nb = r;
        otl = (cfg_m + ROWS - 1) / ROWS;
        rnd_range(0, IFM_DEPTH - cfg_k * cfg_nb, r); cfg_ifm_base = r;
        rnd_range(0, WGT_DEPTH - otl * cfg_k, r);    cfg_wgt_base = r;
        rnd_range(0, BIAS_DEPTH - cfg_m, r);         cfg_bias_base = r;
        cfg_bias_en = 1;
        rnd_range(0, 3, r); cfg_slot_min = (r == 0) ? 50 : 0;
        rnd_range(0, 1, r); serial_mode = r;
        rnd_range(0, 2, r);
        if (r == 0) begin

            cfg_dst_sel = 1; cfg_argmax_en = 0;
            cfg_out_base = cfg_ifm_base + cfg_k * cfg_nb;
            if (cfg_out_base + cfg_m * cfg_nb > IFM_DEPTH) cfg_out_base = cfg_ifm_base - cfg_m * cfg_nb;
            if (cfg_ifm_base < cfg_m * cfg_nb && cfg_out_base + cfg_m * cfg_nb > IFM_DEPTH) begin
                cfg_dst_sel = 0;
                cfg_out_base = 0;
            end
        end else begin
            cfg_dst_sel = 0;
            cfg_out_base = 0;
            cfg_argmax_en = (r == 2) && (cfg_m * cfg_nb + cfg_nb <= OFM_DEPTH);
        end
        if (!cfg_dst_sel && cfg_m * cfg_nb > OFM_DEPTH) begin

            cfg_nb = OFM_DEPTH / (cfg_m + 1);
            if (cfg_nb == 0) cfg_nb = 1;
            if (cfg_m * cfg_nb > OFM_DEPTH) cfg_m = OFM_DEPTH / cfg_nb;
        end
        cfg_am_base = cfg_m * cfg_nb;
        cfg_shift = 20; cfg_act_mode = 1; cfg_mult = 1000;
    endtask

    task automatic expect_error(input int code, input logic [8*40-1:0] what);
        clear_stats();
        latch_ref();
        pulse_start();
        wait_idle(50);
        checks = checks + 1;
        if (!(n_err == 1 && last_err == code && n_tiles == 0 && n_done == 0)) begin
            errors = errors + 1;
            $display("FAIL invalid config %0s: n_err=%0d code=%0d (exp %0d) tiles=%0d done=%0d",
                     what, n_err, last_err, code, n_tiles, n_done);
        end else $display("CHECK invalid config %0s -> ERR_CODE %0d ok", what, code);
    endtask

    task automatic set_base_cfg();
        cfg_m = 10; cfg_k = 32; cfg_nb = 16; cfg_ifm_base = 0; cfg_wgt_base = 0; cfg_bias_base = 0;
        cfg_out_base = 0; cfg_am_base = 160; cfg_slot_min = 0; cfg_bias_en = 1; cfg_dst_sel = 0;
        cfg_argmax_en = 1; cfg_act_mode = 0; cfg_shift = 20; cfg_mult = 1; serial_mode = 0;
    endtask

    initial begin
        rng_seed(32'hC0DE_2026);
        ce_cyc = 0; rnd_ce_on = 0;
        repeat (3) @(posedge clk); #1;
        rst = 0;
        @(posedge clk); #1;
        chk(state_o == ST_IDLE && !busy && !done_evt && !err_evt && !ag_start, "T1 reset state");

        ok_cnt = 0;
        for (c = 0; c < NCFG; c++) begin
            random_legal_cfg();
            rnd_ce_on = (c % 2 == 1);
            clear_stats();
            latch_ref();
            pulse_start();
            scramble_cfg();
            wait_idle(20000);
            checks = checks + 1;
            if (n_done != 1 || n_err != 0 || n_tiles != tiles_exp || chk_len != 4 || x_b != e_nb) begin
                errors = errors + 1;
                $display("FAIL cfg %0d M=%0d K=%0d NB=%0d: done=%0d err=%0d(code %0d) tiles=%0d/%0d check_len=%0d",
                         c, e_m, e_k, e_nb, n_done, n_err, last_err, n_tiles, tiles_exp, chk_len);
            end else ok_cnt = ok_cnt + 1;
            if (n_tiles > 1) chk(min_gap >= e_slot, "tile issue interval >= slot length");
        end
        rnd_ce_on = 0;
        $display("CHECK T2: %0d / %0d random layer configurations executed correctly", ok_cnt, NCFG);

        for (c = 0; c < 3; c++) begin
            set_base_cfg();
            cfg_k = (c == 0) ? 1 : (c == 1) ? 3 : 2;
            cfg_argmax_en = (c == 0);
            cfg_slot_min  = (c == 2) ? 9 : 0;
            clear_stats(); latch_ref(); pulse_start(); wait_idle(5000);
            chk(n_done == 1 && n_err == 0 && n_tiles == tiles_exp, "T2b small-K layer completes");
            chk(e_slot == ((c == 0) ? ROWS + 1 : (c == 1) ? 4 : 9), "T2b reference slot value");
            chk(min_gap >= e_slot, "T2b issue interval >= slot length");
        end
        $display("CHECK T2b: slot-length corner cases (K=1+argmax, K=3, slot_min=9)");

        set_base_cfg(); cfg_k = 0;                                expect_error(1, "K=0");
        set_base_cfg(); cfg_m = 0;                                expect_error(1, "M=0");
        set_base_cfg(); cfg_nb = 0;                               expect_error(1, "NB=0");
        set_base_cfg(); cfg_act_mode = 3;                         expect_error(2, "act mode 3");
        set_base_cfg(); cfg_shift = 48;                           expect_error(3, "shift 48");
        set_base_cfg(); cfg_ifm_base = IFM_DEPTH - 511;           expect_error(4, "IFM range");
        set_base_cfg(); cfg_wgt_base = WGT_DEPTH - 95;            expect_error(5, "WGT range");
        set_base_cfg(); cfg_bias_base = BIAS_DEPTH - 9;           expect_error(6, "BIAS range");
        set_base_cfg(); cfg_argmax_en = 0; cfg_out_base = 100;    expect_error(7, "OUT range");
        set_base_cfg(); cfg_dst_sel = 1;                          expect_error(8, "argmax with dst=IFM");
        set_base_cfg(); cfg_m = 257; cfg_nb = 1; cfg_am_base = 0; cfg_wgt_base = 0; cfg_k = 1;
                        cfg_bias_en = 0;                          expect_error(7, "M=257 into OFM");
        set_base_cfg(); cfg_am_base = 100;                        expect_error(9, "argmax overlaps output");
        set_base_cfg(); cfg_argmax_en = 0; cfg_dst_sel = 1; cfg_out_base = 100;
                                                                  expect_error(9, "in-place IFM overlap");

        set_base_cfg(); cfg_bias_base = BIAS_DEPTH - 9; cfg_bias_en = 0;
        clear_stats(); latch_ref(); pulse_start(); wait_idle(5000);
        chk(n_err == 0 && n_done == 1 && n_tiles == tiles_exp, "bias range ignored when BIAS_EN=0");

        set_base_cfg();
        clear_stats(); latch_ref(); pulse_start();
        repeat (20) @(posedge clk); #1;
        chk(busy, "T4 layer running");
        pulse_start();
        wait_idle(20000);
        chk(n_err == 1 && last_err == 10, "T4 START while busy -> E_START_BUSY");
        chk(n_done == 1 && n_tiles == tiles_exp, "T4 running layer completed unaffected");

        set_base_cfg();
        clear_stats(); latch_ref(); pulse_start();
        repeat (20) @(posedge clk); #1;
        internal_err = 1; @(posedge clk); #1 internal_err = 0;
        wait_idle(20000);
        chk(n_err >= 1 && last_err == 11, "T5 internal error -> E_INTERNAL");

        finish_test("tb_accelerator_controller");
    end
endmodule
`default_nettype wire
