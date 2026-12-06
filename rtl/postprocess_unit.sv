

`default_nettype none

module postprocess_unit #(
    parameter int ROWS    = 4,
    parameter int COLS    = 4,
    parameter int DATA_W  = 8,
    parameter int ACC_W   = 32,
    parameter int DIM_W   = 16,
    parameter int BA_W    = 6,
    parameter int OA_W    = 11,
    parameter int MULT_W  = 16,
    parameter int SHIFT_W = 6
) (
    input  wire logic                       clk,
    input  wire logic                       rst,
    input  wire logic                       ce,

    input  wire logic [ROWS-1:0]            row_valid,
    input  wire logic [ROWS*COLS*ACC_W-1:0] res_flat,

    input  wire logic [DIM_W-1:0]           d_o0,
    input  wire logic [OA_W-1:0]            d_out_base,
    input  wire logic [OA_W-1:0]            d_am_addr,
    input  wire logic                       d_last_otile,
    output logic                            desc_pop,

    input  wire logic [DIM_W-1:0]           cfg_m,
    input  wire logic [DIM_W-1:0]           cfg_nb,
    input  wire logic [BA_W-1:0]            cfg_bias_base,
    input  wire logic                       cfg_bias_en,
    input  wire logic [MULT_W-1:0]          cfg_mult,
    input  wire logic [SHIFT_W-1:0]         cfg_shift,
    input  wire logic signed [DATA_W-1:0]   cfg_zp,
    input  wire logic [1:0]                 cfg_act_mode,
    input  wire logic signed [DATA_W-1:0]   cfg_act_clip,
    input  wire logic                       cfg_argmax_en,

    output logic                            bias_re,
    output logic      [BA_W-1:0]            bias_raddr,
    input  wire logic [ACC_W-1:0]           bias_rdata,

    output logic                            wr_en,
    output logic      [OA_W-1:0]            wr_addr,
    output logic      [COLS*DATA_W-1:0]     wr_data,
    output logic                            wr_is_argmax,

    output logic                            busy,
    output logic                            bias_sat,
    output logic                            quant_clip,
    output logic                            row_written,
    output logic                            wr_collision
);
    localparam logic signed [ACC_W-1:0] ACC_MAX = {1'b0, {(ACC_W-1){1'b1}}};
    localparam logic signed [ACC_W-1:0] ACC_MIN = {1'b1, {(ACC_W-1){1'b0}}};
    localparam int RW = (ROWS > 1) ? $clog2(ROWS) : 1;

    logic                    rv;
    logic [RW-1:0]           r_idx;
    logic [COLS*ACC_W-1:0]   row_acc;
    logic [DIM_W-1:0]        o_c;

    always_comb begin
        r_idx   = '0;
        row_acc = '0;
        for (int r = 0; r < ROWS; r++) begin
            if (row_valid[r]) begin
                r_idx   = r[RW-1:0];
                row_acc = res_flat[r*COLS*ACC_W +: COLS*ACC_W];
            end
        end
    end

    assign rv         = |row_valid;
    assign o_c        = d_o0 + r_idx;
    assign desc_pop   = rv && (r_idx == ROWS - 1) && ce;
    assign bias_re    = rv && cfg_bias_en && ce;
    assign bias_raddr = cfg_bias_base + o_c[BA_W-1:0];

    logic                  s1_valid;
    logic [COLS*ACC_W-1:0] s1_acc;
    logic [DIM_W-1:0]      s1_o;
    logic [OA_W-1:0]       s1_addr;
    logic                  s1_wr;
    logic                  s1_done;
    logic [OA_W-1:0]       s1_am_addr;

    always_ff @(posedge clk) begin
        if (rst) begin
            s1_valid   <= 1'b0;
            s1_acc     <= '0;
            s1_o       <= '0;
            s1_addr    <= '0;
            s1_wr      <= 1'b0;
            s1_done    <= 1'b0;
            s1_am_addr <= '0;
        end else if (ce) begin
            s1_valid <= rv;
            s1_wr    <= rv && (o_c < cfg_m);
            s1_done  <= rv && (r_idx == ROWS - 1) && d_last_otile;
            if (rv) begin
                s1_acc     <= row_acc;
                s1_o       <= o_c;
                s1_addr    <= d_out_base + r_idx * cfg_nb[OA_W-1:0];
                s1_am_addr <= d_am_addr;
            end
        end
    end

    logic signed [ACC_W-1:0] bias_v;
    logic [COLS-1:0]         lane_bsat;
    logic [COLS-1:0]         lane_clip;
    logic [COLS-1:0]         lane_qv;
    logic [COLS-1:0]         lane_av;
    logic [COLS*DATA_W-1:0]  lane_q;
    logic [COLS*DATA_W-1:0]  lane_a;

    assign bias_v = cfg_bias_en ? $signed(bias_rdata) : '0;

    genvar c;
    generate
        for (c = 0; c < COLS; c = c + 1) begin : g_lane
            logic signed [ACC_W-1:0] acc_c;
            logic signed [ACC_W:0]   sum_ext;
            logic signed [ACC_W-1:0] sum_sat;

            assign acc_c   = s1_acc[c*ACC_W +: ACC_W];
            assign sum_ext = acc_c + bias_v;
            assign lane_bsat[c] = sum_ext[ACC_W] ^ sum_ext[ACC_W-1];
            assign sum_sat = lane_bsat[c] ? (sum_ext[ACC_W] ? ACC_MIN : ACC_MAX) : sum_ext[ACC_W-1:0];

            quantization_unit #(
                .DATA_W  (DATA_W),
                .ACC_W   (ACC_W),
                .MULT_W  (MULT_W),
                .SHIFT_W (SHIFT_W)
            ) u_quant (
                .clk       (clk),
                .rst       (rst),
                .ce        (ce),
                .in_valid  (s1_valid),
                .acc       (sum_sat),
                .mult      (cfg_mult),
                .shift     (cfg_shift),
                .zp        (cfg_zp),
                .out_valid (lane_qv[c]),
                .out       (lane_q[c*DATA_W +: DATA_W]),
                .sat_o     (lane_clip[c])
            );

            activation_relu #(
                .DATA_W (DATA_W)
            ) u_act (
                .clk       (clk),
                .rst       (rst),
                .ce        (ce),
                .in_valid  (lane_qv[c]),
                .in        (lane_q[c*DATA_W +: DATA_W]),
                .mode      (cfg_act_mode),
                .zp        (cfg_zp),
                .clip      (cfg_act_clip),
                .out_valid (lane_av[c]),
                .out       (lane_a[c*DATA_W +: DATA_W])
            );
        end
    endgenerate

    localparam int MD = 3;
    logic [MD-1:0]   md_valid;
    logic [MD-1:0]   md_wr;
    logic [MD-1:0]   md_done;
    logic [DIM_W-1:0] md_o    [0:MD-1];
    logic [OA_W-1:0]  md_addr [0:MD-1];
    logic [OA_W-1:0]  md_am   [0:MD-1];

    always_ff @(posedge clk) begin
        if (rst) begin
            md_valid <= '0;
            md_wr    <= '0;
            md_done  <= '0;
        end else if (ce) begin
            md_valid[0] <= s1_valid;
            md_wr[0]    <= s1_wr;
            md_done[0]  <= s1_done;
            md_o[0]     <= s1_o;
            md_addr[0]  <= s1_addr;
            md_am[0]    <= s1_am_addr;
            for (int s = 1; s < MD; s++) begin
                md_valid[s] <= md_valid[s-1];
                md_wr[s]    <= md_wr[s-1];
                md_done[s]  <= md_done[s-1];
                md_o[s]     <= md_o[s-1];
                md_addr[s]  <= md_addr[s-1];
                md_am[s]    <= md_am[s-1];
            end
        end
    end

    logic             row_we;
    logic             am_we;
    logic [OA_W-1:0]  am_addr;
    logic [COLS*DATA_W-1:0] am_data;

    assign row_we = md_valid[MD-1] && md_wr[MD-1];

    argmax_unit #(
        .COLS   (COLS),
        .DATA_W (DATA_W),
        .DIM_W  (DIM_W),
        .OA_W   (OA_W)
    ) u_argmax (
        .clk      (clk),
        .rst      (rst),
        .ce       (ce),
        .enable   (cfg_argmax_en),
        .in_valid (row_we),
        .in_o     (md_o[MD-1]),
        .in_data  (lane_a),
        .in_done  (md_valid[MD-1] && md_done[MD-1]),
        .in_addr  (md_am[MD-1]),
        .wr_en    (am_we),
        .wr_addr  (am_addr),
        .wr_data  (am_data)
    );

    assign wr_en        = row_we | am_we;
    assign wr_is_argmax = am_we;
    assign wr_addr      = am_we ? am_addr : md_addr[MD-1];
    assign wr_data      = am_we ? am_data : lane_a;
    assign row_written  = row_we && !am_we;

    always_ff @(posedge clk) begin
        if (rst) begin
            wr_collision <= 1'b0;
            bias_sat     <= 1'b0;
            quant_clip   <= 1'b0;
        end else if (ce) begin
            if (row_we && am_we) wr_collision <= 1'b1;
            bias_sat   <= s1_valid && (|lane_bsat);
            quant_clip <= |lane_clip;
        end
    end

    assign busy = s1_valid | (|md_valid) | am_we | rv;
endmodule

`default_nettype wire
