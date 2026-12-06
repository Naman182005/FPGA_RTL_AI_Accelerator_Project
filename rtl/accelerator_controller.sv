

`default_nettype none

module accelerator_controller #(
    parameter int ROWS       = 4,
    parameter int COLS       = 4,
    parameter int DATA_W     = 8,
    parameter int DIM_W      = 16,
    parameter int MULT_W     = 16,
    parameter int SHIFT_W    = 6,
    parameter int MAX_SHIFT  = 47,
    parameter int IFM_DEPTH  = 2048,
    parameter int WGT_DEPTH  = 1024,
    parameter int BIAS_DEPTH = 64,
    parameter int OFM_DEPTH  = 256,
    parameter int WA_W       = 10,
    parameter int IA_W       = 11,
    parameter int BA_W       = 6,
    parameter int OA_W       = 11
) (
    input  wire logic                     clk,
    input  wire logic                     rst,
    input  wire logic                     ce,

    input  wire logic                     start,
    input  wire logic                     serial_mode,
    input  wire logic [DIM_W-1:0]         cfg_m,
    input  wire logic [DIM_W-1:0]         cfg_k,
    input  wire logic [DIM_W-1:0]         cfg_nb,
    input  wire logic [DIM_W-1:0]         cfg_ifm_base,
    input  wire logic [DIM_W-1:0]         cfg_wgt_base,
    input  wire logic [DIM_W-1:0]         cfg_bias_base,
    input  wire logic [DIM_W-1:0]         cfg_out_base,
    input  wire logic [DIM_W-1:0]         cfg_am_base,
    input  wire logic [MULT_W-1:0]        cfg_mult,
    input  wire logic [SHIFT_W-1:0]       cfg_shift,
    input  wire logic [DATA_W-1:0]        cfg_zp,
    input  wire logic [1:0]               cfg_act_mode,
    input  wire logic [DATA_W-1:0]        cfg_act_clip,
    input  wire logic                     cfg_bias_en,
    input  wire logic                     cfg_dst_sel,
    input  wire logic                     cfg_argmax_en,
    input  wire logic [DIM_W-1:0]         cfg_slot_min,

    output logic      [DIM_W-1:0]         a_m,
    output logic      [DIM_W-1:0]         a_nb,
    output logic      [BA_W-1:0]          a_bias_base,
    output logic      [MULT_W-1:0]        a_mult,
    output logic      [SHIFT_W-1:0]       a_shift,
    output logic      [DATA_W-1:0]        a_zp,
    output logic      [1:0]               a_act_mode,
    output logic      [DATA_W-1:0]        a_act_clip,
    output logic                          a_bias_en,
    output logic                          a_dst_sel,
    output logic                          a_argmax_en,

    output logic                          ag_start,
    output logic      [DIM_W-1:0]         ag_k_len,
    output logic      [DIM_W-1:0]         ag_slot_len,
    output logic      [WA_W-1:0]          ag_w_base,
    output logic      [IA_W-1:0]          ag_i_base,
    output logic      [DIM_W-1:0]         ag_i_stride,
    input  wire logic                     ag_ready,
    input  wire logic                     ag_active,

    output logic                          desc_push,
    output logic      [DIM_W-1:0]         desc_o0,
    output logic      [OA_W-1:0]          desc_out_base,
    output logic      [OA_W-1:0]          desc_am_addr,
    output logic                          desc_last_otile,
    input  wire logic                     desc_full,
    input  wire logic                     desc_empty,

    input  wire logic                     array_busy,
    input  wire logic                     pp_busy,
    input  wire logic                     internal_err,

    output logic                          busy,
    output logic                          done_evt,
    output logic                          err_evt,
    output logic      [3:0]               err_code,
    output logic                          tile_evt,
    output logic                          stall_evt,
    output logic      [2:0]               state_o
);

    localparam logic [2:0] ST_IDLE  = 3'd0;
    localparam logic [2:0] ST_CHECK = 3'd1;
    localparam logic [2:0] ST_RUN   = 3'd2;
    localparam logic [2:0] ST_DRAIN = 3'd3;
    localparam logic [2:0] ST_DONE  = 3'd4;

    localparam logic [3:0] E_NONE       = 4'd0;
    localparam logic [3:0] E_ZERO_DIM   = 4'd1;
    localparam logic [3:0] E_ACT_MODE   = 4'd2;
    localparam logic [3:0] E_SHIFT      = 4'd3;
    localparam logic [3:0] E_IFM_RANGE  = 4'd4;
    localparam logic [3:0] E_WGT_RANGE  = 4'd5;
    localparam logic [3:0] E_BIAS_RANGE = 4'd6;
    localparam logic [3:0] E_OUT_RANGE  = 4'd7;
    localparam logic [3:0] E_ARGMAX     = 4'd8;
    localparam logic [3:0] E_OVERLAP    = 4'd9;
    localparam logic [3:0] E_START_BUSY = 4'd10;
    localparam logic [3:0] E_INTERNAL   = 4'd11;

    localparam int RSH  = $clog2(ROWS);
    localparam int PW   = 2 * DIM_W;
    localparam int SW   = PW + 1;
    localparam logic [SW-1:0] IFM_D  = IFM_DEPTH;
    localparam logic [SW-1:0] WGT_D  = WGT_DEPTH;
    localparam logic [SW-1:0] BIAS_D = BIAS_DEPTH;
    localparam logic [SW-1:0] OFM_D  = OFM_DEPTH;

    logic [2:0] state;

    logic [DIM_W-1:0]  m_q, k_q, nb_q, ifm_q, wgt_q, bias_q, out_q, am_q, slotmin_q;
    logic [MULT_W-1:0] mult_q;
    logic [SHIFT_W-1:0] shift_q;
    logic [DATA_W-1:0] zp_q, clip_q;
    logic [1:0]        act_q;
    logic              bias_en_q, dst_q, am_en_q, serial_q;

    logic [1:0]        chk_step;
    logic [DIM_W-1:0]  mul_a, mul_b;
    logic [PW-1:0]     mul_p;
    logic [PW-1:0]     p_ifm, p_wgt, p_out;
    logic [DIM_W-1:0]  otiles;
    logic [DIM_W-1:0]  slot_c;
    logic [3:0]        chk_err;

    assign otiles = (m_q + (ROWS - 1)) >> RSH;

    always_comb begin
        case (chk_step)
            2'd0:    begin mul_a = k_q;    mul_b = nb_q; end
            2'd1:    begin mul_a = otiles; mul_b = k_q;  end
            default: begin mul_a = m_q;    mul_b = nb_q; end
        endcase
    end
    assign mul_p = mul_a * mul_b;

    logic [SW-1:0] ifm_end, wgt_end, bias_end, out_end, am_end, dst_depth;
    assign ifm_end   = {{(SW-DIM_W){1'b0}}, ifm_q}  + {1'b0, p_ifm};
    assign wgt_end   = {{(SW-DIM_W){1'b0}}, wgt_q}  + {1'b0, p_wgt};
    assign bias_end  = {{(SW-DIM_W){1'b0}}, bias_q} + {{(SW-DIM_W){1'b0}}, m_q};
    assign out_end   = {{(SW-DIM_W){1'b0}}, out_q}  + {1'b0, p_out};
    assign am_end    = {{(SW-DIM_W){1'b0}}, am_q}   + {{(SW-DIM_W){1'b0}}, nb_q};
    assign dst_depth = dst_q ? IFM_D : OFM_D;

    logic ovl_io, ovl_ao;

    assign ovl_io = ({{(SW-DIM_W){1'b0}}, ifm_q} < out_end) && ({{(SW-DIM_W){1'b0}}, out_q} < ifm_end);
    assign ovl_ao = ({{(SW-DIM_W){1'b0}}, am_q}  < out_end) && ({{(SW-DIM_W){1'b0}}, out_q} < am_end);

    always_comb begin
        chk_err = E_NONE;
        if (m_q == '0 || k_q == '0 || nb_q == '0)               chk_err = E_ZERO_DIM;
        else if (act_q == 2'd3)                                   chk_err = E_ACT_MODE;
        else if (shift_q > MAX_SHIFT)                             chk_err = E_SHIFT;
        else if (ifm_end > IFM_D)                        chk_err = E_IFM_RANGE;
        else if (wgt_end > WGT_D)                        chk_err = E_WGT_RANGE;
        else if (bias_en_q && (bias_end > BIAS_D))       chk_err = E_BIAS_RANGE;
        else if (out_end > dst_depth)                             chk_err = E_OUT_RANGE;
        else if (am_en_q && (dst_q || (m_q > (1 << DATA_W)) || (am_end > OFM_D)))
                                                                  chk_err = E_ARGMAX;
        else if ((dst_q && ovl_io) || (am_en_q && ovl_ao))        chk_err = E_OVERLAP;
    end

    always_comb begin
        slot_c = k_q;
        if (slot_c < COLS)                              slot_c = COLS;
        if (slot_c < ROWS + (am_en_q ? 1 : 0))          slot_c = ROWS + (am_en_q ? 1 : 0);
        if (slot_c < slotmin_q)                         slot_c = slotmin_q;
    end

    logic [DIM_W-1:0] b_idx;
    logic [DIM_W-1:0] o0;
    logic [DIM_W-1:0] slot_q;
    logic [WA_W-1:0]  wb_cur;
    logic [OA_W-1:0]  ob_cur;
    logic [OA_W-1:0]  ob_ot;
    logic [OA_W-1:0]  rows_nb;
    logic             last_ot;
    logic             last_b;
    logic             pipe_empty;
    logic             can_issue;

    logic [DIM_W+RSH-1:0] nb_sh;
    assign nb_sh      = {{RSH{1'b0}}, nb_q} << RSH;
    assign last_ot    = ({1'b0, o0} + ROWS) >= {1'b0, m_q};
    assign last_b     = (b_idx == nb_q - 1'b1);
    assign pipe_empty = !ag_active && !array_busy && !pp_busy && desc_empty;
    assign can_issue  = (state == ST_RUN) && ag_ready && !desc_full && (!serial_q || pipe_empty);

    assign ag_start        = can_issue;
    assign ag_k_len        = k_q;
    assign ag_slot_len     = slot_q;
    assign ag_w_base       = wb_cur;
    assign ag_i_base       = ifm_q[IA_W-1:0] + b_idx[IA_W-1:0];
    assign ag_i_stride     = nb_q;
    assign desc_push       = can_issue;
    assign desc_o0         = o0;
    assign desc_out_base   = ob_ot;
    assign desc_am_addr    = am_q[OA_W-1:0] + b_idx[OA_W-1:0];
    assign desc_last_otile = last_ot;

    assign tile_evt  = can_issue;

    assign stall_evt = (state == ST_RUN) && ag_ready && !can_issue;
    assign busy      = (state != ST_IDLE);
    assign state_o   = state;

    assign a_m         = m_q;
    assign a_nb        = nb_q;
    assign a_bias_base = bias_q[BA_W-1:0];
    assign a_mult      = mult_q;
    assign a_shift     = shift_q;
    assign a_zp        = zp_q;
    assign a_act_mode  = act_q;
    assign a_act_clip  = clip_q;
    assign a_bias_en   = bias_en_q;
    assign a_dst_sel   = dst_q;
    assign a_argmax_en = am_en_q;

    always_ff @(posedge clk) begin
        if (rst) begin
            state     <= ST_IDLE;
            done_evt  <= 1'b0;
            err_evt   <= 1'b0;
            err_code  <= E_NONE;
            chk_step  <= '0;
            m_q <= '0; k_q <= '0; nb_q <= '0; ifm_q <= '0; wgt_q <= '0;
            bias_q <= '0; out_q <= '0; am_q <= '0; slotmin_q <= '0;
            mult_q <= '0; shift_q <= '0; zp_q <= '0; clip_q <= '0; act_q <= '0;
            bias_en_q <= 1'b0; dst_q <= 1'b0; am_en_q <= 1'b0; serial_q <= 1'b0;
            p_ifm <= '0; p_wgt <= '0; p_out <= '0;
            b_idx <= '0; o0 <= '0; slot_q <= '0;
            wb_cur <= '0; ob_cur <= '0; ob_ot <= '0; rows_nb <= '0;
        end else if (ce) begin
            done_evt <= 1'b0;
            err_evt  <= 1'b0;

            if (start && state != ST_IDLE) begin
                err_evt  <= 1'b1;
                err_code <= E_START_BUSY;
            end

            if (internal_err && state != ST_IDLE) begin
                err_evt  <= 1'b1;
                err_code <= E_INTERNAL;
            end

            case (state)
                ST_IDLE: begin
                    if (start) begin
                        m_q <= cfg_m; k_q <= cfg_k; nb_q <= cfg_nb;
                        ifm_q <= cfg_ifm_base; wgt_q <= cfg_wgt_base; bias_q <= cfg_bias_base;
                        out_q <= cfg_out_base; am_q <= cfg_am_base; slotmin_q <= cfg_slot_min;
                        mult_q <= cfg_mult; shift_q <= cfg_shift; zp_q <= cfg_zp;
                        clip_q <= cfg_act_clip; act_q <= cfg_act_mode;
                        bias_en_q <= cfg_bias_en; dst_q <= cfg_dst_sel; am_en_q <= cfg_argmax_en;
                        serial_q <= serial_mode;
                        chk_step <= 2'd0;
                        state    <= ST_CHECK;
                    end
                end

                ST_CHECK: begin
                    case (chk_step)
                        2'd0: p_ifm <= mul_p;
                        2'd1: p_wgt <= mul_p;
                        2'd2: p_out <= mul_p;
                        default: ;
                    endcase
                    if (chk_step != 2'd3) begin
                        chk_step <= chk_step + 1'b1;
                    end else if (chk_err != E_NONE) begin
                        err_evt  <= 1'b1;
                        err_code <= chk_err;
                        state    <= ST_IDLE;
                    end else begin
                        slot_q  <= slot_c;
                        b_idx   <= '0;
                        o0      <= '0;
                        wb_cur  <= wgt_q[WA_W-1:0];
                        ob_cur  <= out_q[OA_W-1:0];
                        ob_ot   <= out_q[OA_W-1:0];
                        rows_nb <= nb_sh[OA_W-1:0];
                        state   <= ST_RUN;
                    end
                end

                ST_RUN: begin
                    if (can_issue) begin
                        if (last_ot) begin
                            o0     <= '0;
                            wb_cur <= wgt_q[WA_W-1:0];
                            ob_cur <= ob_cur + 1'b1;
                            ob_ot  <= ob_cur + 1'b1;
                            b_idx  <= b_idx + 1'b1;
                            if (last_b) state <= ST_DRAIN;
                        end else begin
                            o0     <= o0 + ROWS;
                            wb_cur <= wb_cur + k_q[WA_W-1:0];
                            ob_ot  <= ob_ot + rows_nb;
                        end
                    end
                end

                ST_DRAIN: begin
                    if (pipe_empty) state <= ST_DONE;
                end

                ST_DONE: begin
                    done_evt <= 1'b1;
                    state    <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

`ifndef SYNTHESIS
    initial begin
        if ((1 << RSH) != ROWS) $fatal(1, "accelerator_controller: ROWS (%0d) must be a power of two", ROWS);
        if (MAX_SHIFT >= (1 << SHIFT_W)) $fatal(1, "accelerator_controller: MAX_SHIFT does not fit SHIFT_W");
    end
`endif
endmodule

`default_nettype wire
