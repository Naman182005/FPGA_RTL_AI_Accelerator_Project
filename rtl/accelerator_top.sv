

`default_nettype none

module accelerator_top #(
    parameter int ROWS              = 4,
    parameter int COLS              = 4,
    parameter int DATA_W            = 8,
    parameter int ACC_W             = 32,
    parameter int IFM_DEPTH         = 2048,
    parameter int WGT_DEPTH         = 1024,
    parameter int BIAS_DEPTH        = 64,
    parameter int OFM_DEPTH         = 256,
    parameter bit OPERAND_ISOLATION = 1'b1,
    parameter int FIFO_DEPTH        = 8,
    parameter     IFM_INIT          = "",
    parameter     WGT_INIT          = "",
    parameter     BIAS_INIT         = "",
    parameter     OFM_INIT          = ""
) (
    input  wire logic        clk,
    input  wire logic        rst_n,
    input  wire logic        ce,

    input  wire logic        s_axil_awvalid,
    output logic             s_axil_awready,
    input  wire logic [19:0] s_axil_awaddr,
    input  wire logic        s_axil_wvalid,
    output logic             s_axil_wready,
    input  wire logic [31:0] s_axil_wdata,
    output logic             s_axil_bvalid,
    input  wire logic        s_axil_bready,
    output logic      [1:0]  s_axil_bresp,
    input  wire logic        s_axil_arvalid,
    output logic             s_axil_arready,
    input  wire logic [19:0] s_axil_araddr,
    output logic             s_axil_rvalid,
    input  wire logic        s_axil_rready,
    output logic      [31:0] s_axil_rdata,
    output logic      [1:0]  s_axil_rresp,

    output logic             irq,
    output logic             busy
);

    localparam int DIM_W     = 16;
    localparam int MULT_W    = 16;
    localparam int SHIFT_W   = 6;
    localparam int MAX_SHIFT = ACC_W + MULT_W - 1;
    localparam int IA_W      = $clog2(IFM_DEPTH);
    localparam int WA_W      = $clog2(WGT_DEPTH);
    localparam int BA_W      = $clog2(BIAS_DEPTH);
    localparam int OFA_W     = $clog2(OFM_DEPTH);
    localparam int OA_W      = (IA_W > OFA_W) ? IA_W : OFA_W;
    localparam int CLW       = (COLS > 1) ? $clog2(COLS) : 1;
    localparam int RLW       = (ROWS > 1) ? $clog2(ROWS) : 1;
    localparam int NPE       = ROWS * COLS;
    localparam int PCW       = $clog2(NPE + 1);
    localparam int DESC_W    = DIM_W + 2 * OA_W + 1;

    logic rst_sys, rst_core, soft_rst, clk_en, core_ce;

    reset_controller #(
        .SYNC_STAGES (2),
        .HOLD_CYCLES (4)
    ) u_reset (
        .clk      (clk),
        .rst_n_in (rst_n),
        .soft_rst (soft_rst),
        .rst_sys  (rst_sys),
        .rst_core (rst_core)
    );

    assign core_ce = ce & clk_en;

    logic        bus_req, bus_we, bus_ack, bus_err;
    logic [19:0] bus_addr;
    logic [31:0] bus_wdata, bus_rdata;

    axi_lite_slave #(
        .ADDR_W (20)
    ) u_axil (
        .clk       (clk),
        .rst       (rst_sys),
        .s_awvalid (s_axil_awvalid),
        .s_awready (s_axil_awready),
        .s_awaddr  (s_axil_awaddr),
        .s_wvalid  (s_axil_wvalid),
        .s_wready  (s_axil_wready),
        .s_wdata   (s_axil_wdata),
        .s_bvalid  (s_axil_bvalid),
        .s_bready  (s_axil_bready),
        .s_bresp   (s_axil_bresp),
        .s_arvalid (s_axil_arvalid),
        .s_arready (s_axil_arready),
        .s_araddr  (s_axil_araddr),
        .s_rvalid  (s_axil_rvalid),
        .s_rready  (s_axil_rready),
        .s_rdata   (s_axil_rdata),
        .s_rresp   (s_axil_rresp),
        .bus_req   (bus_req),
        .bus_we    (bus_we),
        .bus_addr  (bus_addr),
        .bus_wdata (bus_wdata),
        .bus_ack   (bus_ack),
        .bus_rdata (bus_rdata),
        .bus_err   (bus_err)
    );

    logic                 start, serial_mode;
    logic [DIM_W-1:0]     cfg_m, cfg_k, cfg_nb, cfg_ifm_base, cfg_wgt_base, cfg_bias_base;
    logic [DIM_W-1:0]     cfg_out_base, cfg_am_base, cfg_slot_min;
    logic [MULT_W-1:0]    cfg_mult;
    logic [SHIFT_W-1:0]   cfg_shift;
    logic [DATA_W-1:0]    cfg_zp, cfg_act_clip;
    logic [1:0]           cfg_act_mode;
    logic                 cfg_bias_en, cfg_dst_sel, cfg_argmax_en;

    logic                 core_busy, done_evt, err_evt, tile_evt, stall_evt;
    logic [3:0]           err_code;
    logic [2:0]           core_state;
    logic                 sat_evt, clip_evt;
    logic [31:0]          p_cycles, p_pe_act, p_tiles, p_rows, p_sat, p_clip, p_stall, p_ce_off;

    logic                 h_ifm_we, h_ifm_re, h_wgt_we, h_wgt_re, h_bias_we, h_bias_re, h_ofm_we, h_ofm_re;
    logic [IA_W-1:0]      h_ifm_addr;
    logic [WA_W-1:0]      h_wgt_addr;
    logic [BA_W-1:0]      h_bias_addr;
    logic [OFA_W-1:0]     h_ofm_addr;
    logic [CLW-1:0]       h_ifm_lane, h_ofm_lane;
    logic [RLW-1:0]       h_wgt_lane;
    logic [ACC_W-1:0]     h_bias_wdata;
    logic [DATA_W-1:0]    h_mem_wdata;
    logic [COLS*DATA_W-1:0] ifm_rdata, ofm_rdata;
    logic [ROWS*DATA_W-1:0] wgt_rdata;
    logic [ACC_W-1:0]     bias_rdata;

    control_registers #(
        .ADDR_W     (20),
        .ROWS       (ROWS),
        .COLS       (COLS),
        .DATA_W     (DATA_W),
        .ACC_W      (ACC_W),
        .DIM_W      (DIM_W),
        .MULT_W     (MULT_W),
        .SHIFT_W    (SHIFT_W),
        .IFM_DEPTH  (IFM_DEPTH),
        .WGT_DEPTH  (WGT_DEPTH),
        .BIAS_DEPTH (BIAS_DEPTH),
        .OFM_DEPTH  (OFM_DEPTH)
    ) u_regs (
        .clk            (clk),
        .rst            (rst_sys),
        .bus_req        (bus_req),
        .bus_we         (bus_we),
        .bus_addr       (bus_addr),
        .bus_wdata      (bus_wdata),
        .bus_ack        (bus_ack),
        .bus_rdata      (bus_rdata),
        .bus_err        (bus_err),
        .core_ce        (core_ce),
        .start          (start),
        .soft_rst       (soft_rst),
        .clk_en         (clk_en),
        .serial_mode    (serial_mode),
        .irq            (irq),
        .cfg_m          (cfg_m),
        .cfg_k          (cfg_k),
        .cfg_nb         (cfg_nb),
        .cfg_ifm_base   (cfg_ifm_base),
        .cfg_wgt_base   (cfg_wgt_base),
        .cfg_bias_base  (cfg_bias_base),
        .cfg_out_base   (cfg_out_base),
        .cfg_am_base    (cfg_am_base),
        .cfg_mult       (cfg_mult),
        .cfg_shift      (cfg_shift),
        .cfg_zp         (cfg_zp),
        .cfg_act_mode   (cfg_act_mode),
        .cfg_act_clip   (cfg_act_clip),
        .cfg_bias_en    (cfg_bias_en),
        .cfg_dst_sel    (cfg_dst_sel),
        .cfg_argmax_en  (cfg_argmax_en),
        .cfg_slot_min   (cfg_slot_min),
        .core_busy      (core_busy),
        .done_evt       (done_evt),
        .err_evt        (err_evt),
        .err_code_in    (err_code),
        .sat_evt        (sat_evt),
        .clip_evt       (clip_evt),
        .core_state     (core_state),
        .perf_cycles    (p_cycles),
        .perf_pe_active (p_pe_act),
        .perf_tiles     (p_tiles),
        .perf_rows      (p_rows),
        .perf_sat       (p_sat),
        .perf_clip      (p_clip),
        .perf_stall     (p_stall),
        .perf_ce_off    (p_ce_off),
        .ifm_we         (h_ifm_we),
        .ifm_re         (h_ifm_re),
        .ifm_addr       (h_ifm_addr),
        .ifm_lane       (h_ifm_lane),
        .ifm_rdata      (ifm_rdata),
        .wgt_we         (h_wgt_we),
        .wgt_re         (h_wgt_re),
        .wgt_addr       (h_wgt_addr),
        .wgt_lane       (h_wgt_lane),
        .wgt_rdata      (wgt_rdata),
        .bias_we        (h_bias_we),
        .bias_re        (h_bias_re),
        .bias_addr      (h_bias_addr),
        .bias_wdata     (h_bias_wdata),
        .bias_rdata     (bias_rdata),
        .ofm_we         (h_ofm_we),
        .ofm_re         (h_ofm_re),
        .ofm_addr       (h_ofm_addr),
        .ofm_lane       (h_ofm_lane),
        .ofm_rdata      (ofm_rdata),
        .mem_wdata      (h_mem_wdata)
    );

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

    logic               desc_push, desc_pop, desc_full, desc_empty, desc_ovf, desc_unf;
    logic [DIM_W-1:0]   desc_o0;
    logic [OA_W-1:0]    desc_out_base, desc_am_addr;
    logic               desc_last_otile;
    logic [DESC_W-1:0]  desc_din, desc_dout;

    logic               array_busy, pp_busy, pp_collision;

    accelerator_controller #(
        .ROWS       (ROWS),
        .COLS       (COLS),
        .DATA_W     (DATA_W),
        .DIM_W      (DIM_W),
        .MULT_W     (MULT_W),
        .SHIFT_W    (SHIFT_W),
        .MAX_SHIFT  (MAX_SHIFT),
        .IFM_DEPTH  (IFM_DEPTH),
        .WGT_DEPTH  (WGT_DEPTH),
        .BIAS_DEPTH (BIAS_DEPTH),
        .OFM_DEPTH  (OFM_DEPTH),
        .WA_W       (WA_W),
        .IA_W       (IA_W),
        .BA_W       (BA_W),
        .OA_W       (OA_W)
    ) u_ctrl (
        .clk             (clk),
        .rst             (rst_core),
        .ce              (core_ce),
        .start           (start),
        .serial_mode     (serial_mode),
        .cfg_m           (cfg_m),
        .cfg_k           (cfg_k),
        .cfg_nb          (cfg_nb),
        .cfg_ifm_base    (cfg_ifm_base),
        .cfg_wgt_base    (cfg_wgt_base),
        .cfg_bias_base   (cfg_bias_base),
        .cfg_out_base    (cfg_out_base),
        .cfg_am_base     (cfg_am_base),
        .cfg_mult        (cfg_mult),
        .cfg_shift       (cfg_shift),
        .cfg_zp          (cfg_zp),
        .cfg_act_mode    (cfg_act_mode),
        .cfg_act_clip    (cfg_act_clip),
        .cfg_bias_en     (cfg_bias_en),
        .cfg_dst_sel     (cfg_dst_sel),
        .cfg_argmax_en   (cfg_argmax_en),
        .cfg_slot_min    (cfg_slot_min),
        .a_m             (a_m),
        .a_nb            (a_nb),
        .a_bias_base     (a_bias_base),
        .a_mult          (a_mult),
        .a_shift         (a_shift),
        .a_zp            (a_zp),
        .a_act_mode      (a_act_mode),
        .a_act_clip      (a_act_clip),
        .a_bias_en       (a_bias_en),
        .a_dst_sel       (a_dst_sel),
        .a_argmax_en     (a_argmax_en),
        .ag_start        (ag_start),
        .ag_k_len        (ag_k_len),
        .ag_slot_len     (ag_slot_len),
        .ag_w_base       (ag_w_base),
        .ag_i_base       (ag_i_base),
        .ag_i_stride     (ag_i_stride),
        .ag_ready        (ag_ready),
        .ag_active       (ag_active),
        .desc_push       (desc_push),
        .desc_o0         (desc_o0),
        .desc_out_base   (desc_out_base),
        .desc_am_addr    (desc_am_addr),
        .desc_last_otile (desc_last_otile),
        .desc_full       (desc_full),
        .desc_empty      (desc_empty),
        .array_busy      (array_busy),
        .pp_busy         (pp_busy),
        .internal_err    (desc_ovf | desc_unf | pp_collision),
        .busy            (core_busy),
        .done_evt        (done_evt),
        .err_evt         (err_evt),
        .err_code        (err_code),
        .tile_evt        (tile_evt),
        .stall_evt       (stall_evt),
        .state_o         (core_state)
    );

    assign busy = core_busy;

    logic             rd_en, s_valid, s_first, s_last;
    logic [WA_W-1:0]  w_raddr;
    logic [IA_W-1:0]  i_raddr;

    address_generator #(
        .WA_W  (WA_W),
        .IA_W  (IA_W),
        .DIM_W (DIM_W)
    ) u_agen (
        .clk      (clk),
        .rst      (rst_core),
        .ce       (core_ce),
        .start    (ag_start),
        .k_len    (ag_k_len),
        .slot_len (ag_slot_len),
        .w_base   (ag_w_base),
        .i_base   (ag_i_base),
        .i_stride (ag_i_stride),
        .ready    (ag_ready),
        .active   (ag_active),
        .rd_en    (rd_en),
        .w_addr   (w_raddr),
        .i_addr   (i_raddr),
        .s_valid  (s_valid),
        .s_first  (s_first),
        .s_last   (s_last)
    );

    logic                   pp_wr_en, pp_wr_is_am;
    logic [OA_W-1:0]        pp_wr_addr;
    logic [COLS*DATA_W-1:0] pp_wr_data;
    logic                   pp_bias_re;
    logic [BA_W-1:0]        pp_bias_raddr;

    input_buffer #(
        .DATA_W    (DATA_W),
        .LANES     (COLS),
        .DEPTH     (IFM_DEPTH),
        .INIT_FILE (IFM_INIT)
    ) u_ifm (
        .clk        (clk),
        .core_sel   (core_busy),
        .host_we    (h_ifm_we),
        .host_waddr (h_ifm_addr),
        .host_lane  (h_ifm_lane),
        .host_wdata (h_mem_wdata),
        .core_we    (pp_wr_en & a_dst_sel & core_ce),
        .core_waddr (pp_wr_addr[IA_W-1:0]),
        .core_wdata (pp_wr_data),
        .core_re    (rd_en),
        .core_raddr (i_raddr),
        .host_re    (h_ifm_re),
        .host_raddr (h_ifm_addr),
        .rdata      (ifm_rdata)
    );

    weight_buffer #(
        .DATA_W    (DATA_W),
        .LANES     (ROWS),
        .DEPTH     (WGT_DEPTH),
        .INIT_FILE (WGT_INIT)
    ) u_wgt (
        .clk        (clk),
        .core_sel   (core_busy),
        .host_we    (h_wgt_we),
        .host_waddr (h_wgt_addr),
        .host_lane  (h_wgt_lane),
        .host_wdata (h_mem_wdata),
        .core_re    (rd_en),
        .core_raddr (w_raddr),
        .host_re    (h_wgt_re),
        .host_raddr (h_wgt_addr),
        .rdata      (wgt_rdata)
    );

    bias_buffer #(
        .ACC_W     (ACC_W),
        .DEPTH     (BIAS_DEPTH),
        .INIT_FILE (BIAS_INIT)
    ) u_bias (
        .clk        (clk),
        .core_sel   (core_busy),
        .host_we    (h_bias_we),
        .host_waddr (h_bias_addr),
        .host_wdata (h_bias_wdata),
        .core_re    (pp_bias_re),
        .core_raddr (pp_bias_raddr),
        .host_re    (h_bias_re),
        .host_raddr (h_bias_addr),
        .rdata      (bias_rdata)
    );

    output_buffer #(
        .DATA_W    (DATA_W),
        .LANES     (COLS),
        .DEPTH     (OFM_DEPTH),
        .INIT_FILE (OFM_INIT)
    ) u_ofm (
        .clk        (clk),
        .core_sel   (core_busy),
        .host_we    (h_ofm_we),
        .host_waddr (h_ofm_addr),
        .host_lane  (h_ofm_lane),
        .host_wdata (h_mem_wdata),
        .core_we    (pp_wr_en & ~a_dst_sel & core_ce),
        .core_waddr (pp_wr_addr[OFA_W-1:0]),
        .core_wdata (pp_wr_data),
        .core_re    (1'b0),
        .core_raddr ({OFA_W{1'b0}}),
        .host_re    (h_ofm_re),
        .host_raddr (h_ofm_addr),
        .rdata      (ofm_rdata)
    );

    logic [ROWS*COLS*ACC_W-1:0] res_flat;
    logic [ROWS-1:0]            row_valid;
    logic [NPE-1:0]             pe_valid;
    logic                       arr_sat;

    systolic_array #(
        .ROWS              (ROWS),
        .COLS              (COLS),
        .DATA_W            (DATA_W),
        .ACC_W             (ACC_W),
        .OPERAND_ISOLATION (OPERAND_ISOLATION)
    ) u_array (
        .clk       (clk),
        .rst       (rst_core),
        .ce        (core_ce),
        .in_valid  (s_valid),
        .in_first  (s_first),
        .in_last   (s_last),
        .a_in      (wgt_rdata),
        .b_in      (ifm_rdata),
        .res_flat  (res_flat),
        .row_valid (row_valid),
        .pe_valid  (pe_valid),
        .sat_any   (arr_sat),
        .busy      (array_busy)
    );

    assign desc_din = {desc_o0, desc_out_base, desc_am_addr, desc_last_otile};

    sync_fifo #(
        .WIDTH (DESC_W),
        .DEPTH (FIFO_DEPTH)
    ) u_desc_fifo (
        .clk       (clk),
        .rst       (rst_core),
        .ce        (core_ce),
        .push      (desc_push),
        .din       (desc_din),
        .pop       (desc_pop),
        .dout      (desc_dout),
        .empty     (desc_empty),
        .full      (desc_full),
        .overflow  (desc_ovf),
        .underflow (desc_unf)
    );

    logic pp_bias_sat, pp_quant_clip, pp_row_written;

    postprocess_unit #(
        .ROWS    (ROWS),
        .COLS    (COLS),
        .DATA_W  (DATA_W),
        .ACC_W   (ACC_W),
        .DIM_W   (DIM_W),
        .BA_W    (BA_W),
        .OA_W    (OA_W),
        .MULT_W  (MULT_W),
        .SHIFT_W (SHIFT_W)
    ) u_post (
        .clk           (clk),
        .rst           (rst_core),
        .ce            (core_ce),
        .row_valid     (row_valid),
        .res_flat      (res_flat),
        .d_o0          (desc_dout[DESC_W-1 -: DIM_W]),
        .d_out_base    (desc_dout[2*OA_W : OA_W+1]),
        .d_am_addr     (desc_dout[OA_W:1]),
        .d_last_otile  (desc_dout[0]),
        .desc_pop      (desc_pop),
        .cfg_m         (a_m),
        .cfg_nb        (a_nb),
        .cfg_bias_base (a_bias_base),
        .cfg_bias_en   (a_bias_en),
        .cfg_mult      (a_mult),
        .cfg_shift     (a_shift),
        .cfg_zp        (a_zp),
        .cfg_act_mode  (a_act_mode),
        .cfg_act_clip  (a_act_clip),
        .cfg_argmax_en (a_argmax_en),
        .bias_re       (pp_bias_re),
        .bias_raddr    (pp_bias_raddr),
        .bias_rdata    (bias_rdata),
        .wr_en         (pp_wr_en),
        .wr_addr       (pp_wr_addr),
        .wr_data       (pp_wr_data),
        .wr_is_argmax  (pp_wr_is_am),
        .busy          (pp_busy),
        .bias_sat      (pp_bias_sat),
        .quant_clip    (pp_quant_clip),
        .row_written   (pp_row_written),
        .wr_collision  (pp_collision)
    );

    logic [PCW-1:0] pe_cnt;
    always_comb begin
        pe_cnt = '0;
        for (int p = 0; p < NPE; p++) pe_cnt = pe_cnt + {{(PCW-1){1'b0}}, pe_valid[p]};
    end

    logic perf_clr;
    assign perf_clr = start & ~core_busy;
    assign sat_evt  = core_ce & (arr_sat | pp_bias_sat);
    assign clip_evt = core_ce & pp_quant_clip;

    performance_counter #(.WIDTH(32), .INC_W(1)) u_pc_cycles (
        .clk(clk), .rst(rst_core), .ce(core_ce), .clr(perf_clr), .en(core_busy),
        .inc(1'b1), .count(p_cycles), .ovf());
    performance_counter #(.WIDTH(32), .INC_W(PCW)) u_pc_pe (
        .clk(clk), .rst(rst_core), .ce(core_ce), .clr(perf_clr), .en(1'b1),
        .inc(pe_cnt), .count(p_pe_act), .ovf());
    performance_counter #(.WIDTH(32), .INC_W(1)) u_pc_tiles (
        .clk(clk), .rst(rst_core), .ce(core_ce), .clr(perf_clr), .en(tile_evt),
        .inc(1'b1), .count(p_tiles), .ovf());
    performance_counter #(.WIDTH(32), .INC_W(1)) u_pc_rows (
        .clk(clk), .rst(rst_core), .ce(core_ce), .clr(perf_clr), .en(pp_row_written),
        .inc(1'b1), .count(p_rows), .ovf());
    performance_counter #(.WIDTH(32), .INC_W(1)) u_pc_sat (
        .clk(clk), .rst(rst_core), .ce(core_ce), .clr(perf_clr), .en(arr_sat | pp_bias_sat),
        .inc(1'b1), .count(p_sat), .ovf());
    performance_counter #(.WIDTH(32), .INC_W(1)) u_pc_clip (
        .clk(clk), .rst(rst_core), .ce(core_ce), .clr(perf_clr), .en(pp_quant_clip),
        .inc(1'b1), .count(p_clip), .ovf());
    performance_counter #(.WIDTH(32), .INC_W(1)) u_pc_stall (
        .clk(clk), .rst(rst_core), .ce(core_ce), .clr(perf_clr), .en(stall_evt),
        .inc(1'b1), .count(p_stall), .ovf());
    performance_counter #(.WIDTH(32), .INC_W(1)) u_pc_ceoff (
        .clk(clk), .rst(rst_core), .ce(1'b1), .clr(perf_clr), .en(core_busy & ~core_ce),
        .inc(1'b1), .count(p_ce_off), .ovf());

`ifndef SYNTHESIS
    initial begin
        if (DATA_W < 2 || DATA_W > 16) $fatal(1, "accelerator_top: DATA_W must be 2..16");
        if (ACC_W < 2 * DATA_W + 1 || ACC_W < 32) $fatal(1, "accelerator_top: ACC_W must be >= max(32, 2*DATA_W+1)");
        if (ROWS < 2 || COLS < 2) $fatal(1, "accelerator_top: ROWS and COLS must be >= 2");
    end
`endif
endmodule

`default_nettype wire
