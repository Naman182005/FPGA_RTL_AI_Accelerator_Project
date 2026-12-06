

`default_nettype none

module accumulator #(
    parameter int IN_W  = 16,
    parameter int ACC_W = 32
) (
    input  wire logic                    clk,
    input  wire logic                    rst,
    input  wire logic                    ce,
    input  wire logic                    valid,
    input  wire logic                    first,
    input  wire logic                    last,
    input  wire logic signed [IN_W-1:0]  in,
    output logic      signed [ACC_W-1:0] acc,
    output logic      signed [ACC_W-1:0] result,
    output logic                         sat_o
);
    localparam logic signed [ACC_W-1:0] ACC_MAX = {1'b0, {(ACC_W-1){1'b1}}};
    localparam logic signed [ACC_W-1:0] ACC_MIN = {1'b1, {(ACC_W-1){1'b0}}};

    logic signed [ACC_W-1:0] base;
    logic signed [ACC_W-1:0] in_ext;
    logic signed [ACC_W:0]   sum_ext;
    logic                    ovf;
    logic signed [ACC_W-1:0] next;

    assign base    = first ? '0 : acc;
    assign in_ext  = in;
    assign sum_ext = base + in_ext;
    assign ovf     = sum_ext[ACC_W] ^ sum_ext[ACC_W-1];
    assign next    = ovf ? (sum_ext[ACC_W] ? ACC_MIN : ACC_MAX) : sum_ext[ACC_W-1:0];

    always_ff @(posedge clk) begin
        if (rst) begin
            acc    <= '0;
            result <= '0;
            sat_o  <= 1'b0;
        end else if (ce) begin
            sat_o <= valid & ovf;
            if (valid) begin
                acc <= next;
                if (last) result <= next;
            end
        end
    end

`ifndef SYNTHESIS
    initial begin
        if (ACC_W < IN_W + 1) $fatal(1, "accumulator: ACC_W (%0d) must exceed IN_W (%0d)", ACC_W, IN_W);
    end
`endif
endmodule

`default_nettype wire
