

`default_nettype none

module quantization_unit #(
    parameter int DATA_W  = 8,
    parameter int ACC_W   = 32,
    parameter int MULT_W  = 16,
    parameter int SHIFT_W = 6
) (
    input  wire logic                      clk,
    input  wire logic                      rst,
    input  wire logic                      ce,
    input  wire logic                      in_valid,
    input  wire logic signed [ACC_W-1:0]   acc,
    input  wire logic        [MULT_W-1:0]  mult,
    input  wire logic        [SHIFT_W-1:0] shift,
    input  wire logic signed [DATA_W-1:0]  zp,
    output logic                           out_valid,
    output logic      signed [DATA_W-1:0]  out,
    output logic                           sat_o
);
    localparam int PROD_W = ACC_W + MULT_W + 1;
    localparam int QMAX   = (1 << (DATA_W - 1)) - 1;
    localparam int QMIN   = -(1 << (DATA_W - 1));

    logic signed [MULT_W:0]   mult_s;
    logic signed [PROD_W-1:0] prod_c;
    logic signed [PROD_W-1:0] prod_q;
    logic        [SHIFT_W-1:0] shift_q;
    logic signed [DATA_W-1:0]  zp_q;
    logic                     v1;

    assign mult_s = {1'b0, mult};
    assign prod_c = acc * mult_s;

    always_ff @(posedge clk) begin
        if (rst) begin
            v1      <= 1'b0;
            prod_q  <= '0;
            shift_q <= '0;
            zp_q    <= '0;
        end else if (ce) begin
            v1 <= in_valid;
            if (in_valid) begin
                prod_q  <= prod_c;
                shift_q <= shift;
                zp_q    <= zp;
            end
        end
    end

    logic        [PROD_W-1:0] round_add;
    logic signed [PROD_W-1:0] rounded;
    logic signed [PROD_W-1:0] shifted;
    logic signed [PROD_W:0]   biased;
    logic signed [DATA_W-1:0] q_c;
    logic                     clip_c;

    assign round_add = (shift_q == '0) ? '0 : ({{(PROD_W-1){1'b0}}, 1'b1} << (shift_q - 1'b1));

    assign rounded   = prod_q + $signed(round_add);
    assign shifted   = rounded >>> shift_q;
    assign biased    = shifted + zp_q;

    always_comb begin
        clip_c = 1'b0;
        if (biased > QMAX) begin
            q_c    = QMAX[DATA_W-1:0];
            clip_c = 1'b1;
        end else if (biased < QMIN) begin
            q_c    = QMIN[DATA_W-1:0];
            clip_c = 1'b1;
        end else begin
            q_c = biased[DATA_W-1:0];
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            out_valid <= 1'b0;
            out       <= '0;
            sat_o     <= 1'b0;
        end else if (ce) begin
            out_valid <= v1;
            sat_o     <= v1 & clip_c;
            if (v1) out <= q_c;
        end
    end

`ifndef SYNTHESIS
    initial begin
        if ((1 << SHIFT_W) - 1 > PROD_W - 2)
            $display("quantization_unit: note - shift values above %0d are rejected by the controller", PROD_W - 2);
    end
`endif
endmodule

`default_nettype wire
