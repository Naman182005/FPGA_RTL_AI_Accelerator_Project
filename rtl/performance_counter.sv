

`default_nettype none

module performance_counter #(
    parameter int WIDTH = 32,
    parameter int INC_W = 8
) (
    input  wire logic             clk,
    input  wire logic             rst,
    input  wire logic             ce,
    input  wire logic             clr,
    input  wire logic             en,
    input  wire logic [INC_W-1:0] inc,
    output logic      [WIDTH-1:0] count,
    output logic                  ovf
);
    logic [WIDTH:0] sum;

    assign sum = {1'b0, count} + {{(WIDTH+1-INC_W){1'b0}}, inc};

    always_ff @(posedge clk) begin
        if (rst) begin
            count <= '0;
            ovf   <= 1'b0;
        end else if (clr) begin
            count <= '0;
            ovf   <= 1'b0;
        end else if (ce && en) begin
            if (sum[WIDTH]) begin
                count <= '1;
                ovf   <= 1'b1;
            end else begin
                count <= sum[WIDTH-1:0];
            end
        end
    end

`ifndef SYNTHESIS
    initial begin
        if (INC_W > WIDTH) $fatal(1, "performance_counter: INC_W (%0d) must be <= WIDTH (%0d)", INC_W, WIDTH);
    end
`endif
endmodule

`default_nettype wire
