

`default_nettype none

module processing_element #(
    parameter int DATA_W            = 8,
    parameter int ACC_W             = 32,
    parameter bit OPERAND_ISOLATION = 1'b1
) (
    input  wire logic                     clk,
    input  wire logic                     rst,
    input  wire logic                     ce,
    input  wire logic signed [DATA_W-1:0] a_in,
    input  wire logic signed [DATA_W-1:0] b_in,
    input  wire logic                     valid_in,
    input  wire logic                     first_in,
    input  wire logic                     last_in,
    output logic      signed [DATA_W-1:0] a_out,
    output logic      signed [DATA_W-1:0] b_out,
    output logic                          valid_out,
    output logic                          first_out,
    output logic                          last_out,
    output logic      signed [ACC_W-1:0]  result,
    output logic                          sat_o
);
    logic signed [2*DATA_W-1:0] prod;
    logic signed [ACC_W-1:0]    acc_unused;

    mac_unit #(
        .DATA_W            (DATA_W),
        .OPERAND_ISOLATION (OPERAND_ISOLATION)
    ) u_mac (
        .en   (valid_in),
        .a    (a_in),
        .b    (b_in),
        .prod (prod)
    );

    accumulator #(
        .IN_W  (2*DATA_W),
        .ACC_W (ACC_W)
    ) u_acc (
        .clk    (clk),
        .rst    (rst),
        .ce     (ce),
        .valid  (valid_in),
        .first  (first_in),
        .last   (last_in),
        .in     (prod),
        .acc    (acc_unused),
        .result (result),
        .sat_o  (sat_o)
    );

    always_ff @(posedge clk) begin
        if (rst) begin
            a_out     <= '0;
            b_out     <= '0;
            valid_out <= 1'b0;
            first_out <= 1'b0;
            last_out  <= 1'b0;
        end else if (ce) begin
            valid_out <= valid_in;
            first_out <= valid_in & first_in;
            last_out  <= valid_in & last_in;
            if (valid_in) begin
                a_out <= a_in;
                b_out <= b_in;
            end
        end
    end
endmodule

`default_nettype wire
