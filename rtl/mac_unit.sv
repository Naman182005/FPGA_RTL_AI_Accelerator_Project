

`default_nettype none

module mac_unit #(
    parameter int DATA_W            = 8,
    parameter bit OPERAND_ISOLATION = 1'b1
) (
    input  wire logic                       en,
    input  wire logic signed [DATA_W-1:0]   a,
    input  wire logic signed [DATA_W-1:0]   b,
    output logic      signed [2*DATA_W-1:0] prod
);
    logic signed [DATA_W-1:0] a_iso;
    logic signed [DATA_W-1:0] b_iso;

    assign a_iso = (OPERAND_ISOLATION && !en) ? '0 : a;
    assign b_iso = (OPERAND_ISOLATION && !en) ? '0 : b;

    assign prod = a_iso * b_iso;

`ifndef SYNTHESIS
    initial begin
        if (DATA_W < 2 || DATA_W > 16) $fatal(1, "mac_unit: DATA_W=%0d out of supported range 2..16", DATA_W);
    end
`endif
endmodule

`default_nettype wire
