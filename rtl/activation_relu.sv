

`default_nettype none

module activation_relu #(
    parameter int DATA_W = 8
) (
    input  wire logic                     clk,
    input  wire logic                     rst,
    input  wire logic                     ce,
    input  wire logic                     in_valid,
    input  wire logic signed [DATA_W-1:0] in,
    input  wire logic        [1:0]        mode,
    input  wire logic signed [DATA_W-1:0] zp,
    input  wire logic signed [DATA_W-1:0] clip,
    output logic                          out_valid,
    output logic      signed [DATA_W-1:0] out
);
    logic signed [DATA_W-1:0] relu_c;
    logic signed [DATA_W-1:0] y_c;

    assign relu_c = (in < zp) ? zp : in;

    always_comb begin
        case (mode)
            2'd1:    y_c = relu_c;
            2'd2:    y_c = (relu_c > clip) ? clip : relu_c;
            default: y_c = in;
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            out_valid <= 1'b0;
            out       <= '0;
        end else if (ce) begin
            out_valid <= in_valid;
            if (in_valid) out <= y_c;
        end
    end
endmodule

`default_nettype wire
