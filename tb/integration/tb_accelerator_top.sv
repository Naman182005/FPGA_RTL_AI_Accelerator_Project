

`timescale 1ns/1ps
`default_nettype none

module tb_accelerator_top;
    `include "net_config.svh"

    localparam int ROWS = NET_ROWS, COLS = NET_COLS, DATA_W = 8;
    localparam int IFM_DEPTH = NET_IFM_DEPTH, WGT_DEPTH = NET_WGT_DEPTH, BIAS_DEPTH = NET_BIAS_DEPTH, OFM_DEPTH = NET_OFM_DEPTH;
    localparam logic [7:0] LG_IFM = $clog2(IFM_DEPTH), LG_WGT = $clog2(WGT_DEPTH),
                           LG_BIAS = $clog2(BIAS_DEPTH), LG_OFM = $clog2(OFM_DEPTH);

    logic        clk = 1'b0;
    logic        rst_n = 1'b0;
    logic        ce = 1'b1;
    logic        awvalid = 1'b0, wvalid = 1'b0, bready = 1'b0, arvalid = 1'b0, rready = 1'b0;
    logic [19:0] awaddr = '0, araddr = '0;
    logic [31:0] wdata = '0;
    logic        awready, wready, bvalid, arready, rvalid, irq, busy;
    logic [1:0]  bresp, rresp;
    logic [31:0] rdata;
    int          errors = 0;

    always #5 clk = ~clk;

`ifdef FRONTDOOR
    localparam IFM_F = "", WGT_F = "", BIAS_F = "";
`else
    localparam IFM_F = "data/generated/ifm_init.hex";
    localparam WGT_F = "data/generated/wgt_init.hex";
    localparam BIAS_F = "data/generated/bias_init.hex";
`endif

    accelerator_top #(
        .ROWS (ROWS), .COLS (COLS), .DATA_W (DATA_W), .ACC_W (32),
        .IFM_DEPTH (IFM_DEPTH), .WGT_DEPTH (WGT_DEPTH), .BIAS_DEPTH (BIAS_DEPTH), .OFM_DEPTH (OFM_DEPTH),
        .IFM_INIT (IFM_F), .WGT_INIT (WGT_F), .BIAS_INIT (BIAS_F)
    ) dut (
        .clk (clk), .rst_n (rst_n), .ce (ce),
        .s_axil_awvalid (awvalid), .s_axil_awready (awready), .s_axil_awaddr (awaddr),
        .s_axil_wvalid (wvalid), .s_axil_wready (wready), .s_axil_wdata (wdata),
        .s_axil_bvalid (bvalid), .s_axil_bready (bready), .s_axil_bresp (bresp),
        .s_axil_arvalid (arvalid), .s_axil_arready (arready), .s_axil_araddr (araddr),
        .s_axil_rvalid (rvalid), .s_axil_rready (rready), .s_axil_rdata (rdata), .s_axil_rresp (rresp),
        .irq (irq), .busy (busy)
    );

    `include "axil_bfm.svh"

    logic [COLS*DATA_W-1:0] ifm_img  [0:IFM_DEPTH-1];
    logic [ROWS*DATA_W-1:0] wgt_img  [0:WGT_DEPTH-1];
    logic [31:0]            bias_img [0:BIAS_DEPTH-1];
    logic [COLS*DATA_W-1:0] exp_l1   [0:NET_L1_M*NET_NB-1];
    logic [COLS*DATA_W-1:0] exp_out  [0:NET_L2_M*NET_NB-1];
    logic [COLS*DATA_W-1:0] exp_cls  [0:NET_NB-1];
    logic [7:0]  labels   [0:NET_N_BATCH-1];

    task automatic frontdoor_load();
        for (int w = 0; w < NET_L1_K * NET_NB; w++)
            for (int l = 0; l < COLS; l++)
                wr(ea(MEM_IFM, w * COLS + l), {24'd0, ifm_img[w][l*8 +: 8]});
        for (int w = 0; w < NET_L2_WGT + ((NET_L2_M + ROWS - 1) / ROWS) * NET_L2_K; w++)
            for (int l = 0; l < ROWS; l++)
                wr(ea(MEM_WGT, w * ROWS + l), {24'd0, wgt_img[w][l*8 +: 8]});
        for (int w = 0; w < NET_L2_BIAS + NET_L2_M; w++)
            wr(ea(MEM_BIAS, w), bias_img[w]);
    endtask

    task automatic program_layer1();
        wr(R_M, NET_L1_M);           wr(R_K, NET_L1_K);           wr(R_NB, NET_NB);
        wr(R_IFM_BASE, NET_L1_IFM);  wr(R_WGT_BASE, NET_L1_WGT);  wr(R_BIAS_BASE, NET_L1_BIAS);
        wr(R_OUT_BASE, NET_L1_OUT);  wr(R_AM_BASE, 0);
        wr(R_MULT, NET_L1_MULT);     wr(R_SHIFT, NET_L1_SHIFT);   wr(R_ZP, 0);
        wr(R_ACT_CFG, 32'h0000_7F01);
        wr(R_LAYER_CFG, 32'b011);
    endtask

    task automatic program_layer2();
        wr(R_M, NET_L2_M);           wr(R_K, NET_L2_K);           wr(R_NB, NET_NB);
        wr(R_IFM_BASE, NET_L2_IFM);  wr(R_WGT_BASE, NET_L2_WGT);  wr(R_BIAS_BASE, NET_L2_BIAS);
        wr(R_OUT_BASE, NET_L2_OUT);  wr(R_AM_BASE, NET_ARGMAX_BASE);
        wr(R_MULT, NET_L2_MULT);     wr(R_SHIFT, NET_L2_SHIFT);   wr(R_ZP, 0);
        wr(R_ACT_CFG, 32'h0000_7F00);
        wr(R_LAYER_CFG, 32'b101);
    endtask

    task automatic run_layer(input logic [8*40-1:0] name, output int cyc);
        logic [31:0] st, v;
        int wc;
        wr(R_CTRL, 32'h1);
        wait_irq(200000, wc);
        rd(R_STATUS, st);
        if (st[1] !== 1'b1 || st[2] !== 1'b0 || st[0] !== 1'b0) begin
            rd(R_ERR_CODE, v);
            $display("FAIL %s: STATUS=%h ERR_CODE=%0d", name, st, v);
            errors = errors + 1;
        end
        rd(R_P_CYCLES, v); cyc = v;
        wr(R_STATUS, 32'h1E);
    endtask

    task automatic wait_idle(input int max_cycles);
        int c;
        c = 0;
        @(posedge clk);
        while (busy && c < max_cycles) begin
            @(posedge clk);
            c = c + 1;
        end
        if (busy) begin
            $display("FAIL timeout waiting for idle");
            errors = errors + 1;
        end
        #1;
    endtask

    task automatic print_perf(input logic [8*40-1:0] tag);
        logic [31:0] c, p, t, r, s, cl, stl, co;
        rd(R_P_CYCLES, c); rd(R_P_PE_ACT, p); rd(R_P_TILES, t); rd(R_P_ROWS, r);
        rd(R_P_SAT, s); rd(R_P_CLIP, cl); rd(R_P_STALL, stl); rd(R_P_CE_OFF, co);
        $display("PERF %s cycles=%0d pe_active=%0d tiles=%0d rows=%0d sat=%0d clip=%0d stall=%0d ce_off=%0d",
                 tag, c, p, t, r, s, cl, stl, co);
    endtask

    task automatic compare_region(input logic [8*40-1:0] name, input logic [19:0] region, input int base,
                                  input int nwords, input int which, output int mism);
        logic [31:0] v;
        logic [COLS*DATA_W-1:0] e;
        mism = 0;
        for (int w = 0; w < nwords; w++) begin
            case (which)
                0: e = exp_l1[w];
                1: e = exp_out[w];
                default: e = exp_cls[w];
            endcase
            for (int l = 0; l < COLS; l++) begin
                rd(ea(region, (base + w) * COLS + l), v);
                if (v[7:0] !== e[l*8 +: 8] || v[31:8] !== {24{e[l*8+7]}}) begin
                    if (mism < 8)
                        $display("FAIL %s word %0d lane %0d: got %0d expected %0d", name, w, l,
                                 $signed(v[7:0]), $signed(e[l*8 +: 8]));
                    mism = mism + 1;
                end
            end
        end
        if (mism != 0) errors = errors + 1;
        $display("CHECK %s: %0d values compared, %0d mismatches", name, nwords * COLS, mism);
    endtask

    task automatic clear_ofm();
        for (int w = 0; w < NET_L2_M * NET_NB + NET_NB; w++)
            for (int l = 0; l < COLS; l++)
                wr(ea(MEM_OFM, w * COLS + l), 32'h0000_0055);
    endtask

    task automatic check_l2_and_accuracy(input logic [8*40-1:0] tag);
        int mism, correct;
        logic [31:0] v;
        $display("INFO checking layer 2 results: %0s", tag);
        compare_region("layer2 logits", MEM_OFM, NET_L2_OUT, NET_L2_M * NET_NB, 1, mism);
        compare_region("argmax classes", MEM_OFM, NET_ARGMAX_BASE, NET_NB, 2, mism);
        correct = 0;
        for (int s = 0; s < NET_N_BATCH; s++) begin
            rd(ea(MEM_OFM, NET_ARGMAX_BASE * COLS + s), v);
            if (v == {24'd0, labels[s]}) correct = correct + 1;
        end
        $display("ACCURACY %s: %0d / %0d images classified correctly by the RTL", tag, correct, NET_N_BATCH);
    endtask

    task automatic expect_cfg_error(input logic [8*40-1:0] name, input int code);
        logic [31:0] st, v;
        int wc;
        wr(R_CTRL, 32'h1);
        wait_irq(100, wc);
        rd(R_STATUS, st);
        rd(R_ERR_CODE, v);
        if (st[2] !== 1'b1 || st[1] !== 1'b0 || v !== code) begin
            $display("FAIL invalid-config %s: STATUS=%h ERR_CODE=%0d expected %0d", name, st, v, code);
            errors = errors + 1;
        end else begin
            $display("CHECK invalid-config %s -> ERR_CODE %0d ok", name, v);
        end
        wr(R_STATUS, 32'h1E);
    endtask

    logic ce_random = 1'b0;
    always @(posedge clk) begin
        if (ce_random) begin
            #1;
            ce = ($urandom_range(0, 99) < 70);
        end
    end

    logic [31:0] v;
    logic [1:0]  resp;
    int          cyc_l1, cyc_l2, cyc_s1, cyc_s2, cyc_ce, mism, wc;
    int          nz_ifm, nz_wgt, nz_exp;

    initial begin
        $readmemh("data/generated/ifm_init.hex",  ifm_img);
        $readmemh("data/generated/wgt_init.hex",  wgt_img);
        $readmemh("data/generated/bias_init.hex", bias_img);
        $readmemh("data/generated/expected_l1.hex",    exp_l1);
        $readmemh("data/generated/expected_out.hex",   exp_out);
        $readmemh("data/generated/expected_class.hex", exp_cls);
        $readmemh("data/generated/labels.hex", labels);

        nz_ifm = 0; nz_wgt = 0; nz_exp = 0;
        for (int i = 0; i < IFM_DEPTH; i++)        if (ifm_img[i] != '0) nz_ifm = nz_ifm + 1;
        for (int i = 0; i < WGT_DEPTH; i++)        if (wgt_img[i] != '0) nz_wgt = nz_wgt + 1;
        for (int i = 0; i < NET_L1_M*NET_NB; i++)  if (exp_l1[i]  != '0) nz_exp = nz_exp + 1;
        if (nz_ifm == 0 || nz_wgt == 0 || nz_exp == 0) begin
            $display("ERROR data sanity: empty memory image (nonzero words ifm=%0d wgt=%0d exp_l1=%0d) - .hex files not loaded?",
                     nz_ifm, nz_wgt, nz_exp);
            errors = errors + 1;
        end else
            $display("INFO data sanity: nonzero words ifm=%0d wgt=%0d exp_l1=%0d", nz_ifm, nz_wgt, nz_exp);

        repeat (3) @(posedge clk);
        rst_n = 1'b1;
        repeat (10) @(posedge clk);

        rd(R_VERSION, v);   check32("VERSION", v, 32'h0001_0000);
        rd(R_HW_CFG, v);    check32("HW_CFG", v, {8'd32, 8'd8, COLS[7:0], ROWS[7:0]});
        rd(R_HW_MEM, v);    check32("HW_MEM", v, {LG_OFM, LG_BIAS, LG_WGT, LG_IFM});
        rd(R_STATUS, v);    check32("STATUS reset", v, 32'h0);
        rd(R_CORE_CFG, v);  check32("CORE_CFG reset", v, 32'h2);
        rd(R_ACT_CFG, v);   check32("ACT_CFG reset", v, 32'h7F00);
        $display("CHECK T1 reset/discovery done (errors so far %0d)", errors);

        wr(R_M, 32'hFFFF_1234); rd(R_M, v); check32("M width mask", v, 32'h1234);
        wr(R_SHIFT, 32'hFF);    rd(R_SHIFT, v); check32("SHIFT width mask", v, 32'h3F);
        axil_write(20'h000FC, 32'h1, resp); check32("SLVERR unmapped CSR write", resp, 2'b10);
        axil_read(20'h00048, v, resp);      check32("SLVERR unmapped CSR read", resp, 2'b10);
        axil_read(20'h50000, v, resp);      check32("SLVERR unmapped region", resp, 2'b10);
        axil_write(ea(MEM_BIAS, BIAS_DEPTH), 32'h1, resp); check32("SLVERR bias out of range", resp, 2'b10);
        axil_read(ea(MEM_OFM, OFM_DEPTH * COLS), v, resp); check32("SLVERR ofm out of range", resp, 2'b10);
        wr(MEM_OFM + 20'h4, 32'hFFFF_FF80);  rd(MEM_OFM + 20'h4, v); check32("OFM lane write/readback (sign ext)", v, 32'hFFFF_FF80);
        wr(MEM_BIAS + 20'h0FC, 32'h8000_0001); rd(MEM_BIAS + 20'h0FC, v); check32("BIAS write/readback", v, 32'h8000_0001);
        $display("CHECK T2 register/bus checks done (errors so far %0d)", errors);

`ifdef FRONTDOOR
        $display("INFO T3 loading memories through AXI-Lite (front door)");
        frontdoor_load();
`else
        $display("INFO T3 memories preloaded from Python-generated $readmemh files");
`endif

        rd(ea(MEM_IFM, 5 * COLS + (COLS - 1)), v); check32("IFM spot", v[7:0], ifm_img[5][(COLS-1)*8 +: 8]);
        rd(ea(MEM_WGT, 7 * ROWS + (ROWS - 1)), v); check32("WGT spot", v[7:0], wgt_img[7][(ROWS-1)*8 +: 8]);
        rd(ea(MEM_BIAS, 3), v);               check32("BIAS spot", v, bias_img[3]);

        wr(R_CORE_CFG, 32'h3);
        program_layer1();
        run_layer("layer1", cyc_l1);
        print_perf("layer1_pipelined");
        compare_region("layer1 hidden activations", MEM_IFM, NET_L1_OUT, NET_L1_M * NET_NB, 0, mism);
        program_layer2();
        clear_ofm();
        run_layer("layer2", cyc_l2);
        print_perf("layer2_pipelined");
        check_l2_and_accuracy("pipelined");

        wr(R_CORE_CFG, 32'h7);
        program_layer1();
        run_layer("layer1 serial", cyc_s1);
        print_perf("layer1_serial");
        compare_region("serial layer1 hidden activations", MEM_IFM, NET_L1_OUT, NET_L1_M * NET_NB, 0, mism);
        program_layer2();
        clear_ofm();
        run_layer("layer2 serial", cyc_s2);
        print_perf("layer2_serial");
        check_l2_and_accuracy("serial");
        if (!(cyc_s1 > cyc_l1 && cyc_s2 > cyc_l2)) begin
            $display("FAIL serial mode expected to need more cycles");
            errors = errors + 1;
        end
        $display("SPEEDUP layer1 %0d -> %0d cycles, layer2 %0d -> %0d cycles", cyc_s1, cyc_l1, cyc_s2, cyc_l2);

        wr(R_CORE_CFG, 32'h3);
        program_layer2();
        clear_ofm();
        ce_random = 1'b1;
        run_layer("layer2 random-ce", cyc_ce);
        ce_random = 1'b0;
        @(posedge clk); #1 ce = 1'b1;
        print_perf("layer2_random_ce");
        check_l2_and_accuracy("random-ce");
        rd(R_P_CE_OFF, v);
        if (cyc_ce != cyc_l2 || v == 0) begin
            $display("FAIL clock enable: active cycles %0d (expected %0d), ce_off cycles %0d (expected > 0)", cyc_ce, cyc_l2, v);
            errors = errors + 1;
        end else begin
            $display("CHECK clock enable: active cycles unchanged (%0d), %0d gated cycles", cyc_ce, v);
        end

        program_layer2();
        wr(R_K, 0);                         expect_cfg_error("K=0", 1);
        wr(R_K, NET_L2_K);
        wr(R_ACT_CFG, 32'h3);               expect_cfg_error("act mode 3", 2);
        wr(R_ACT_CFG, 32'h7F00);
        wr(R_SHIFT, 48);                    expect_cfg_error("shift 48", 3);
        wr(R_SHIFT, NET_L2_SHIFT);
        wr(R_IFM_BASE, IFM_DEPTH - 1);      expect_cfg_error("IFM range", 4);
        wr(R_IFM_BASE, NET_L2_IFM);
        wr(R_WGT_BASE, WGT_DEPTH - 1);      expect_cfg_error("WGT range", 5);
        wr(R_WGT_BASE, NET_L2_WGT);
        wr(R_BIAS_BASE, BIAS_DEPTH - 5);    expect_cfg_error("BIAS range", 6);
        wr(R_BIAS_BASE, NET_L2_BIAS);
        wr(R_OUT_BASE, OFM_DEPTH - NET_L2_M * NET_NB + 1); expect_cfg_error("OUT range", 7);
        wr(R_OUT_BASE, NET_L2_OUT);
        wr(R_LAYER_CFG, 32'b111);           expect_cfg_error("argmax with dst=IFM", 8);
        wr(R_LAYER_CFG, 32'b101);

        wr(R_AM_BASE, NET_L2_OUT);          expect_cfg_error("argmax overlaps output", 9);
        wr(R_AM_BASE, NET_ARGMAX_BASE);
        program_layer1();
        wr(R_OUT_BASE, NET_L1_IFM);         expect_cfg_error("in-place IFM overlap", 9);
        rd(R_P_TILES, v);                   check32("no tiles issued by rejected configs", v, 32'h0);

        program_layer2();
        clear_ofm();
        wr(R_CTRL, 32'h1);
        repeat (20) @(posedge clk);
        wr(R_CTRL, 32'h1);
        wait_idle(200000);
        rd(R_STATUS, v);
        rd(R_ERR_CODE, v);
        if (v !== 10) begin
            $display("FAIL start-while-busy: ERR_CODE=%0d expected 10", v);
            errors = errors + 1;
        end
        rd(R_STATUS, v);
        if (v[1] !== 1'b1) begin
            $display("FAIL start-while-busy: running layer did not complete (STATUS=%h)", v);
            errors = errors + 1;
        end
        check_l2_and_accuracy("after start-while-busy");
        wr(R_STATUS, 32'h1E);

        wr(R_CTRL, 32'h1);
        repeat (10) @(posedge clk);
        axil_read(MEM_IFM, v, resp);        check32("SLVERR IFM read while busy", resp, 2'b10);
        axil_write(MEM_WGT, 32'h1, resp);   check32("SLVERR WGT write while busy", resp, 2'b10);
        rd(R_STATUS, v);                    check32("STATUS.BUSY while running", v[0], 1'b1);
        wait_idle(200000);
        wr(R_STATUS, 32'h1E);

        clear_ofm();
        wr(R_CTRL, 32'h1);
        repeat (30) @(posedge clk);
        wr(R_CTRL, 32'h2);
        repeat (10) @(posedge clk);
        rd(R_STATUS, v);
        if (v[0] !== 1'b0 || v[1] !== 1'b0) begin
            $display("FAIL soft reset: STATUS=%h (expected idle, not done)", v);
            errors = errors + 1;
        end
        rd(R_M, v);                         check32("config kept across soft reset", v, NET_L2_M);
        clear_ofm();
        run_layer("layer2 after soft reset", cyc_ce);
        check_l2_and_accuracy("after soft reset");

        for (int l = 0; l < COLS; l++) wr(ea(MEM_IFM, (IFM_DEPTH - 1) * COLS + l), 32'd100);
        for (int l = 0; l < ROWS; l++)
            wr(ea(MEM_WGT, (WGT_DEPTH - 1) * ROWS + l), (l == 0) ? 32'd127 : (l == 1) ? 32'hFFFF_FF81 : 32'd0);
        wr(ea(MEM_BIAS, BIAS_DEPTH - 2), 32'h7FFF_FFF0);
        wr(ea(MEM_BIAS, BIAS_DEPTH - 1), 32'h8000_0010);
        clear_ofm();
        wr(R_M, 2);  wr(R_K, 1);  wr(R_NB, 1);
        wr(R_IFM_BASE, IFM_DEPTH - 1); wr(R_WGT_BASE, WGT_DEPTH - 1); wr(R_BIAS_BASE, BIAS_DEPTH - 2);
        wr(R_OUT_BASE, 0); wr(R_AM_BASE, 0);
        wr(R_MULT, 1); wr(R_SHIFT, 24); wr(R_ZP, 0);
        wr(R_ACT_CFG, 32'h0000_7F00);
        wr(R_LAYER_CFG, 32'b001);
        run_layer("bias saturation", cyc_ce);
        mism = 0;
        for (int o = 0; o < 2; o++)
            for (int l = 0; l < COLS; l++) begin
                rd(ea(MEM_OFM, o * COLS + l), v);
                if (v !== ((o == 0) ? 32'd127 : 32'hFFFF_FF80)) begin
                    if (mism < 4) $display("FAIL bias saturation neuron %0d lane %0d: got %0d", o, l, $signed(v));
                    mism = mism + 1;
                end
            end
        if (mism != 0) errors = errors + 1;
        else $display("CHECK T12 bias-add saturation: +2^31 and -2^31 clamp correctly (%0d values)", 2 * COLS);

        if (errors == 0) $display("TEST_RESULT: PASS tb_accelerator_top");
        else             $display("TEST_RESULT: FAIL tb_accelerator_top (%0d errors)", errors);
        $finish;
    end

    initial begin
        #50_000_000;
        $display("FAIL watchdog timeout");
        $display("TEST_RESULT: FAIL tb_accelerator_top (watchdog)");
        $finish;
    end
endmodule

`default_nettype wire
