

`default_nettype none

module systolic_array #(
    parameter int ROWS              = 4,
    parameter int COLS              = 4,
    parameter int DATA_W            = 8,
    parameter int ACC_W             = 32,
    parameter bit OPERAND_ISOLATION = 1'b1
) (
    input  wire logic                          clk,
    input  wire logic                          rst,
    input  wire logic                          ce,

    input  wire logic                          in_valid,
    input  wire logic                          in_first,
    input  wire logic                          in_last,
    input  wire logic [ROWS*DATA_W-1:0]        a_in,
    input  wire logic [COLS*DATA_W-1:0]        b_in,

    output logic      [ROWS*COLS*ACC_W-1:0]    res_flat,
    output logic      [ROWS-1:0]               row_valid,

    output logic      [ROWS*COLS-1:0]          pe_valid,
    output logic                               sat_any,
    output logic                               busy
);
    localparam int HC = COLS + 1;
    localparam int VR = ROWS + 1;

    logic [ROWS*HC*DATA_W-1:0] a_bus;
    logic [ROWS*HC-1:0]        v_bus;
    logic [ROWS*HC-1:0]        f_bus;
    logic [ROWS*HC-1:0]        l_bus;
    logic [VR*COLS*DATA_W-1:0] b_bus;
    logic [ROWS*COLS-1:0]      sat_vec;
    logic [ROWS-1:0]           skew_busy;

    genvar i, j;
    generate
        for (i = 0; i < ROWS; i = i + 1) begin : g_rskew
            if (i == 0) begin : g_direct
                assign a_bus[(0*HC+0)*DATA_W +: DATA_W] = a_in[0 +: DATA_W];
                assign v_bus[0] = in_valid;
                assign f_bus[0] = in_first;
                assign l_bus[0] = in_last;
                assign skew_busy[0] = 1'b0;
            end else begin : g_delay
                logic [DATA_W-1:0] sk_a [0:i-1];
                logic [i-1:0]      sk_v;
                logic [i-1:0]      sk_f;
                logic [i-1:0]      sk_l;
                always_ff @(posedge clk) begin
                    if (rst) begin
                        sk_v <= '0;
                        sk_f <= '0;
                        sk_l <= '0;
                    end else if (ce) begin
                        sk_a[0] <= a_in[i*DATA_W +: DATA_W];
                        sk_v[0] <= in_valid;
                        sk_f[0] <= in_first & in_valid;
                        sk_l[0] <= in_last & in_valid;
                        for (int s = 1; s < i; s++) begin
                            sk_a[s] <= sk_a[s-1];
                            sk_v[s] <= sk_v[s-1];
                            sk_f[s] <= sk_f[s-1];
                            sk_l[s] <= sk_l[s-1];
                        end
                    end
                end
                assign a_bus[(i*HC+0)*DATA_W +: DATA_W] = sk_a[i-1];
                assign v_bus[i*HC] = sk_v[i-1];
                assign f_bus[i*HC] = sk_f[i-1];
                assign l_bus[i*HC] = sk_l[i-1];
                assign skew_busy[i] = |sk_v;
            end
        end

        for (j = 0; j < COLS; j = j + 1) begin : g_cskew
            if (j == 0) begin : g_direct
                assign b_bus[0 +: DATA_W] = b_in[0 +: DATA_W];
            end else begin : g_delay
                logic [DATA_W-1:0] sk_b [0:j-1];
                always_ff @(posedge clk) begin
                    if (ce) begin
                        sk_b[0] <= b_in[j*DATA_W +: DATA_W];
                        for (int s = 1; s < j; s++) sk_b[s] <= sk_b[s-1];
                    end
                end
                assign b_bus[j*DATA_W +: DATA_W] = sk_b[j-1];
            end
        end

        for (i = 0; i < ROWS; i = i + 1) begin : g_row
            for (j = 0; j < COLS; j = j + 1) begin : g_col
                processing_element #(
                    .DATA_W            (DATA_W),
                    .ACC_W             (ACC_W),
                    .OPERAND_ISOLATION (OPERAND_ISOLATION)
                ) u_pe (
                    .clk       (clk),
                    .rst       (rst),
                    .ce        (ce),
                    .a_in      (a_bus[(i*HC+j)*DATA_W +: DATA_W]),
                    .b_in      (b_bus[(i*COLS+j)*DATA_W +: DATA_W]),
                    .valid_in  (v_bus[i*HC+j]),
                    .first_in  (f_bus[i*HC+j]),
                    .last_in   (l_bus[i*HC+j]),
                    .a_out     (a_bus[(i*HC+j+1)*DATA_W +: DATA_W]),
                    .b_out     (b_bus[((i+1)*COLS+j)*DATA_W +: DATA_W]),
                    .valid_out (v_bus[i*HC+j+1]),
                    .first_out (f_bus[i*HC+j+1]),
                    .last_out  (l_bus[i*HC+j+1]),
                    .result    (res_flat[(i*COLS+j)*ACC_W +: ACC_W]),
                    .sat_o     (sat_vec[i*COLS+j])
                );
                assign pe_valid[i*COLS+j] = v_bus[i*HC+j];
            end

            assign row_valid[i] = v_bus[i*HC+COLS] & l_bus[i*HC+COLS];
        end
    endgenerate

    assign sat_any = |sat_vec;
    assign busy    = (|v_bus) | (|skew_busy);

`ifndef SYNTHESIS
    initial begin
        if (ROWS < 1 || COLS < 1) $fatal(1, "systolic_array: ROWS/COLS must be >= 1");
    end
`endif
endmodule

`default_nettype wire
