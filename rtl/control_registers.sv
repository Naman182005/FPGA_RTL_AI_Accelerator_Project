

`default_nettype none

module control_registers #(
    parameter int ADDR_W     = 20,
    parameter int ROWS       = 4,
    parameter int COLS       = 4,
    parameter int DATA_W     = 8,
    parameter int ACC_W      = 32,
    parameter int DIM_W      = 16,
    parameter int MULT_W     = 16,
    parameter int SHIFT_W    = 6,
    parameter int IFM_DEPTH  = 2048,
    parameter int WGT_DEPTH  = 1024,
    parameter int BIAS_DEPTH = 64,
    parameter int OFM_DEPTH  = 256,
    parameter logic [31:0] VERSION = 32'h0001_0000
) (
    input  wire logic                 clk,
    input  wire logic                 rst,

    input  wire logic                 bus_req,
    input  wire logic                 bus_we,
    input  wire logic [ADDR_W-1:0]    bus_addr,
    input  wire logic [31:0]          bus_wdata,
    output logic                      bus_ack,
    output logic      [31:0]          bus_rdata,
    output logic                      bus_err,

    input  wire logic                 core_ce,
    output logic                      start,
    output logic                      soft_rst,
    output logic                      clk_en,
    output logic                      serial_mode,
    output logic                      irq,

    output logic      [DIM_W-1:0]     cfg_m,
    output logic      [DIM_W-1:0]     cfg_k,
    output logic      [DIM_W-1:0]     cfg_nb,
    output logic      [DIM_W-1:0]     cfg_ifm_base,
    output logic      [DIM_W-1:0]     cfg_wgt_base,
    output logic      [DIM_W-1:0]     cfg_bias_base,
    output logic      [DIM_W-1:0]     cfg_out_base,
    output logic      [DIM_W-1:0]     cfg_am_base,
    output logic      [MULT_W-1:0]    cfg_mult,
    output logic      [SHIFT_W-1:0]   cfg_shift,
    output logic      [DATA_W-1:0]    cfg_zp,
    output logic      [1:0]           cfg_act_mode,
    output logic      [DATA_W-1:0]    cfg_act_clip,
    output logic                      cfg_bias_en,
    output logic                      cfg_dst_sel,
    output logic                      cfg_argmax_en,
    output logic      [DIM_W-1:0]     cfg_slot_min,

    input  wire logic                 core_busy,
    input  wire logic                 done_evt,
    input  wire logic                 err_evt,
    input  wire logic [3:0]           err_code_in,
    input  wire logic                 sat_evt,
    input  wire logic                 clip_evt,
    input  wire logic [2:0]           core_state,

    input  wire logic [31:0]          perf_cycles,
    input  wire logic [31:0]          perf_pe_active,
    input  wire logic [31:0]          perf_tiles,
    input  wire logic [31:0]          perf_rows,
    input  wire logic [31:0]          perf_sat,
    input  wire logic [31:0]          perf_clip,
    input  wire logic [31:0]          perf_stall,
    input  wire logic [31:0]          perf_ce_off,

    output logic                      ifm_we,
    output logic                      ifm_re,
    output logic [$clog2(IFM_DEPTH)-1:0] ifm_addr,
    output logic [((COLS > 1) ? $clog2(COLS) : 1)-1:0] ifm_lane,
    input  wire logic [COLS*DATA_W-1:0]  ifm_rdata,
    output logic                      wgt_we,
    output logic                      wgt_re,
    output logic [$clog2(WGT_DEPTH)-1:0] wgt_addr,
    output logic [((ROWS > 1) ? $clog2(ROWS) : 1)-1:0] wgt_lane,
    input  wire logic [ROWS*DATA_W-1:0]  wgt_rdata,
    output logic                      bias_we,
    output logic                      bias_re,
    output logic [$clog2(BIAS_DEPTH)-1:0] bias_addr,
    output logic [ACC_W-1:0]          bias_wdata,
    input  wire logic [ACC_W-1:0]     bias_rdata,
    output logic                      ofm_we,
    output logic                      ofm_re,
    output logic [$clog2(OFM_DEPTH)-1:0] ofm_addr,
    output logic [((COLS > 1) ? $clog2(COLS) : 1)-1:0] ofm_lane,
    input  wire logic [COLS*DATA_W-1:0]  ofm_rdata,
    output logic      [DATA_W-1:0]    mem_wdata
);
    localparam int CLW = (COLS > 1) ? $clog2(COLS) : 1;
    localparam int RLW = (ROWS > 1) ? $clog2(ROWS) : 1;
    localparam int CSH = $clog2(COLS);
    localparam int RSH = $clog2(ROWS);
    localparam int EW  = 14;
    localparam logic [7:0] P_ROWS = ROWS;
    localparam logic [7:0] P_COLS = COLS;
    localparam logic [7:0] P_DW   = DATA_W;
    localparam logic [7:0] P_AW   = ACC_W;
    localparam logic [7:0] P_LI   = $clog2(IFM_DEPTH);
    localparam logic [7:0] P_LW   = $clog2(WGT_DEPTH);
    localparam logic [7:0] P_LB   = $clog2(BIAS_DEPTH);
    localparam logic [7:0] P_LO   = $clog2(OFM_DEPTH);
    localparam logic [31:0] HW_CFG_W = {P_AW, P_DW, P_COLS, P_ROWS};
    localparam logic [31:0] HW_MEM_W = {P_LO, P_LB, P_LW, P_LI};

    localparam logic [7:0] A_CTRL      = 8'h00;
    localparam logic [7:0] A_STATUS    = 8'h04;
    localparam logic [7:0] A_ERR_CODE  = 8'h08;
    localparam logic [7:0] A_M         = 8'h0C;
    localparam logic [7:0] A_K         = 8'h10;
    localparam logic [7:0] A_NB        = 8'h14;
    localparam logic [7:0] A_IFM_BASE  = 8'h18;
    localparam logic [7:0] A_WGT_BASE  = 8'h1C;
    localparam logic [7:0] A_BIAS_BASE = 8'h20;
    localparam logic [7:0] A_OUT_BASE  = 8'h24;
    localparam logic [7:0] A_AM_BASE   = 8'h28;
    localparam logic [7:0] A_MULT      = 8'h2C;
    localparam logic [7:0] A_SHIFT     = 8'h30;
    localparam logic [7:0] A_ZP        = 8'h34;
    localparam logic [7:0] A_ACT_CFG   = 8'h38;
    localparam logic [7:0] A_LAYER_CFG = 8'h3C;
    localparam logic [7:0] A_SLOT_MIN  = 8'h40;
    localparam logic [7:0] A_CORE_CFG  = 8'h44;
    localparam logic [7:0] A_P_CYCLES  = 8'h50;
    localparam logic [7:0] A_P_PE_ACT  = 8'h54;
    localparam logic [7:0] A_P_TILES   = 8'h58;
    localparam logic [7:0] A_P_ROWS    = 8'h5C;
    localparam logic [7:0] A_P_SAT     = 8'h60;
    localparam logic [7:0] A_P_CLIP    = 8'h64;
    localparam logic [7:0] A_P_STALL   = 8'h68;
    localparam logic [7:0] A_P_CE_OFF  = 8'h6C;
    localparam logic [7:0] A_HW_CFG    = 8'h70;
    localparam logic [7:0] A_HW_MEM    = 8'h74;
    localparam logic [7:0] A_VERSION   = 8'h78;

    localparam logic [3:0] R_CSR  = 4'd0;
    localparam logic [3:0] R_IFM  = 4'd1;
    localparam logic [3:0] R_WGT  = 4'd2;
    localparam logic [3:0] R_BIAS = 4'd3;
    localparam logic [3:0] R_OFM  = 4'd4;

    logic [3:0]    region;
    logic [7:0]    csr_off;
    logic [EW-1:0] elem;
    logic          csr_hit;
    logic          in_range;
    logic          mem_ok;

    assign region  = bus_addr[19:16];
    assign csr_off = {bus_addr[7:2], 2'b00};
    assign elem    = bus_addr[EW+1:2];

    always_comb begin
        case (region)
            R_IFM:   in_range = (elem >> CSH) < IFM_DEPTH;
            R_WGT:   in_range = (elem >> RSH) < WGT_DEPTH;
            R_BIAS:  in_range = elem < BIAS_DEPTH;
            R_OFM:   in_range = (elem >> CSH) < OFM_DEPTH;
            default: in_range = 1'b0;
        endcase
    end
    assign mem_ok = in_range && !core_busy;

    always_comb begin
        case (csr_off)
            A_CTRL, A_STATUS, A_ERR_CODE, A_M, A_K, A_NB, A_IFM_BASE, A_WGT_BASE,
            A_BIAS_BASE, A_OUT_BASE, A_AM_BASE, A_MULT, A_SHIFT, A_ZP, A_ACT_CFG,
            A_LAYER_CFG, A_SLOT_MIN, A_CORE_CFG, A_P_CYCLES, A_P_PE_ACT, A_P_TILES, A_P_ROWS,
            A_P_SAT, A_P_CLIP, A_P_STALL, A_P_CE_OFF, A_HW_CFG, A_HW_MEM, A_VERSION:
                csr_hit = (bus_addr[15:8] == '0);
            default: csr_hit = 1'b0;
        endcase
    end

    logic acc_ok;
    assign acc_ok = (region == R_CSR) ? csr_hit : mem_ok;

    logic mem_go;
    assign mem_go    = bus_req && acc_ok && (region != R_CSR);
    assign ifm_we    = mem_go &&  bus_we && (region == R_IFM);
    assign ifm_re    = mem_go && !bus_we && (region == R_IFM);
    assign wgt_we    = mem_go &&  bus_we && (region == R_WGT);
    assign wgt_re    = mem_go && !bus_we && (region == R_WGT);
    assign bias_we   = mem_go &&  bus_we && (region == R_BIAS);
    assign bias_re   = mem_go && !bus_we && (region == R_BIAS);
    assign ofm_we    = mem_go &&  bus_we && (region == R_OFM);
    assign ofm_re    = mem_go && !bus_we && (region == R_OFM);
    assign ifm_addr  = elem[CSH +: $clog2(IFM_DEPTH)];
    assign ifm_lane  = elem[CLW-1:0];
    assign wgt_addr  = elem[RSH +: $clog2(WGT_DEPTH)];
    assign wgt_lane  = elem[RLW-1:0];
    assign bias_addr = elem[$clog2(BIAS_DEPTH)-1:0];
    assign ofm_addr  = elem[CSH +: $clog2(OFM_DEPTH)];
    assign ofm_lane  = elem[CLW-1:0];
    assign mem_wdata = bus_wdata[DATA_W-1:0];
    assign bias_wdata = {{(ACC_W-31){bus_wdata[31]}}, bus_wdata[30:0]};

    logic irq_en;
    logic done_s, err_s, sat_s, clip_s;
    logic [3:0] err_code;
    logic start_pend;

    always_ff @(posedge clk) begin
        if (rst) begin
            irq_en        <= 1'b0;
            clk_en        <= 1'b1;
            serial_mode   <= 1'b0;
            start_pend    <= 1'b0;
            soft_rst      <= 1'b0;
            done_s        <= 1'b0;
            err_s         <= 1'b0;
            sat_s         <= 1'b0;
            clip_s        <= 1'b0;
            err_code      <= 4'd0;
            cfg_m         <= '0;
            cfg_k         <= '0;
            cfg_nb        <= '0;
            cfg_ifm_base  <= '0;
            cfg_wgt_base  <= '0;
            cfg_bias_base <= '0;
            cfg_out_base  <= '0;
            cfg_am_base   <= '0;
            cfg_mult      <= '0;
            cfg_shift     <= '0;
            cfg_zp        <= '0;
            cfg_act_mode  <= 2'd0;
            cfg_act_clip  <= {1'b0, {(DATA_W-1){1'b1}}};
            cfg_bias_en   <= 1'b0;
            cfg_dst_sel   <= 1'b0;
            cfg_argmax_en <= 1'b0;
            cfg_slot_min  <= '0;
        end else begin
            soft_rst <= 1'b0;
            if (core_ce) start_pend <= 1'b0;

            if (bus_req && bus_we && csr_hit && region == R_CSR && csr_off == A_STATUS) begin
                if (bus_wdata[1]) done_s <= 1'b0;
                if (bus_wdata[2]) err_s  <= 1'b0;
                if (bus_wdata[3]) sat_s  <= 1'b0;
                if (bus_wdata[4]) clip_s <= 1'b0;
            end
            if (done_evt) done_s <= 1'b1;
            if (err_evt)  begin err_s <= 1'b1; err_code <= err_code_in; end
            if (sat_evt)  sat_s  <= 1'b1;
            if (clip_evt) clip_s <= 1'b1;

            if (bus_req && bus_we && csr_hit && region == R_CSR) begin
                case (csr_off)
                    A_CTRL: begin
                        if (bus_wdata[0]) begin
                            start_pend <= 1'b1;

                            done_s <= 1'b0;
                            if (!core_busy) begin err_s <= 1'b0; err_code <= 4'd0; end
                        end
                        soft_rst <= bus_wdata[1];
                    end
                    A_CORE_CFG: begin
                        irq_en      <= bus_wdata[0];
                        clk_en      <= bus_wdata[1];
                        serial_mode <= bus_wdata[2];
                    end
                    A_M:         cfg_m         <= bus_wdata[DIM_W-1:0];
                    A_K:         cfg_k         <= bus_wdata[DIM_W-1:0];
                    A_NB:        cfg_nb        <= bus_wdata[DIM_W-1:0];
                    A_IFM_BASE:  cfg_ifm_base  <= bus_wdata[DIM_W-1:0];
                    A_WGT_BASE:  cfg_wgt_base  <= bus_wdata[DIM_W-1:0];
                    A_BIAS_BASE: cfg_bias_base <= bus_wdata[DIM_W-1:0];
                    A_OUT_BASE:  cfg_out_base  <= bus_wdata[DIM_W-1:0];
                    A_AM_BASE:   cfg_am_base   <= bus_wdata[DIM_W-1:0];
                    A_MULT:      cfg_mult      <= bus_wdata[MULT_W-1:0];
                    A_SHIFT:     cfg_shift     <= bus_wdata[SHIFT_W-1:0];
                    A_ZP:        cfg_zp        <= bus_wdata[DATA_W-1:0];
                    A_ACT_CFG: begin
                        cfg_act_mode <= bus_wdata[1:0];
                        cfg_act_clip <= bus_wdata[8 +: DATA_W];
                    end
                    A_LAYER_CFG: begin
                        cfg_bias_en   <= bus_wdata[0];
                        cfg_dst_sel   <= bus_wdata[1];
                        cfg_argmax_en <= bus_wdata[2];
                    end
                    A_SLOT_MIN:  cfg_slot_min  <= bus_wdata[DIM_W-1:0];
                    default: ;
                endcase
            end
        end
    end

    assign start = start_pend & core_ce;
    assign irq   = irq_en & (done_s | err_s);

    logic [31:0] csr_rdata;
    always_comb begin
        csr_rdata = 32'd0;
        case (csr_off)
            A_CTRL:      csr_rdata = {31'd0, start_pend};
            A_CORE_CFG:  csr_rdata = {29'd0, serial_mode, clk_en, irq_en};
            A_STATUS:    csr_rdata = {23'd0, core_state, irq, clip_s, sat_s, err_s, done_s, core_busy};
            A_ERR_CODE:  csr_rdata = {28'd0, err_code};
            A_M:         csr_rdata = cfg_m;
            A_K:         csr_rdata = cfg_k;
            A_NB:        csr_rdata = cfg_nb;
            A_IFM_BASE:  csr_rdata = cfg_ifm_base;
            A_WGT_BASE:  csr_rdata = cfg_wgt_base;
            A_BIAS_BASE: csr_rdata = cfg_bias_base;
            A_OUT_BASE:  csr_rdata = cfg_out_base;
            A_AM_BASE:   csr_rdata = cfg_am_base;
            A_MULT:      csr_rdata = cfg_mult;
            A_SHIFT:     csr_rdata = cfg_shift;
            A_ZP:        csr_rdata = cfg_zp;
            A_ACT_CFG:   begin csr_rdata[1:0] = cfg_act_mode; csr_rdata[8 +: DATA_W] = cfg_act_clip; end
            A_LAYER_CFG: csr_rdata = {29'd0, cfg_argmax_en, cfg_dst_sel, cfg_bias_en};
            A_SLOT_MIN:  csr_rdata = cfg_slot_min;
            A_P_CYCLES:  csr_rdata = perf_cycles;
            A_P_PE_ACT:  csr_rdata = perf_pe_active;
            A_P_TILES:   csr_rdata = perf_tiles;
            A_P_ROWS:    csr_rdata = perf_rows;
            A_P_SAT:     csr_rdata = perf_sat;
            A_P_CLIP:    csr_rdata = perf_clip;
            A_P_STALL:   csr_rdata = perf_stall;
            A_P_CE_OFF:  csr_rdata = perf_ce_off;
            A_HW_CFG:    csr_rdata = HW_CFG_W;
            A_HW_MEM:    csr_rdata = HW_MEM_W;
            A_VERSION:   csr_rdata = VERSION;
            default:     csr_rdata = 32'd0;
        endcase
    end

    logic        rsp_v, rsp_err, rsp_we;
    logic [3:0]  rsp_region;
    logic [EW-1:0] rsp_elem;
    logic [31:0] rsp_csr;

    always_ff @(posedge clk) begin
        if (rst) begin
            rsp_v      <= 1'b0;
            rsp_err    <= 1'b0;
            rsp_we     <= 1'b0;
            rsp_region <= '0;
            rsp_elem   <= '0;
            rsp_csr    <= '0;
        end else begin
            rsp_v <= bus_req;
            if (bus_req) begin
                rsp_err    <= !acc_ok;
                rsp_we     <= bus_we;
                rsp_region <= region;
                rsp_elem   <= elem;
                rsp_csr    <= csr_rdata;
            end
        end
    end

    function automatic logic [31:0] sext_lane(input logic [DATA_W-1:0] v);
        sext_lane = {{(32-DATA_W){v[DATA_W-1]}}, v};
    endfunction

    always_comb begin
        bus_rdata = 32'd0;
        if (!rsp_we && !rsp_err) begin
            case (rsp_region)
                R_CSR:  bus_rdata = rsp_csr;
                R_IFM:  bus_rdata = sext_lane(ifm_rdata[rsp_elem[CLW-1:0]*DATA_W +: DATA_W]);
                R_WGT:  bus_rdata = sext_lane(wgt_rdata[rsp_elem[RLW-1:0]*DATA_W +: DATA_W]);
                R_BIAS: bus_rdata = bias_rdata[31:0];
                R_OFM:  bus_rdata = sext_lane(ofm_rdata[rsp_elem[CLW-1:0]*DATA_W +: DATA_W]);
                default: bus_rdata = 32'd0;
            endcase
        end
    end
    assign bus_ack = rsp_v;
    assign bus_err = rsp_err;

`ifndef SYNTHESIS
    initial begin
        if ((1 << CSH) != COLS || (1 << RSH) != ROWS)
            $fatal(1, "control_registers: ROWS and COLS must be powers of two");
        if (IFM_DEPTH * COLS > (1 << EW) || WGT_DEPTH * ROWS > (1 << EW) ||
            OFM_DEPTH * COLS > (1 << EW) || BIAS_DEPTH > (1 << EW))
            $fatal(1, "control_registers: a memory exceeds the 16K-element address window");
        if (ACC_W < 32) $fatal(1, "control_registers: ACC_W must be >= 32");
        if (ADDR_W != 20) $fatal(1, "control_registers: ADDR_W must be 20 for this address map");
    end
`endif
endmodule

`default_nettype wire
