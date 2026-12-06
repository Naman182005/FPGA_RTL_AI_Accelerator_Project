

`timescale 1ns/1ps
`default_nettype none
module tb_processing_element;
    int errors = 0;
    `include "tb_util.svh"

    logic clk = 0, rst = 1, ce = 1;
    logic signed [7:0] a_in = 0, b_in = 0;
    logic valid_in = 0, first_in = 0, last_in = 0;
    logic signed [7:0] a_out, b_out;
    logic valid_out, first_out, last_out, sat_o;
    logic signed [31:0] result;
    always #5 clk = ~clk;

    processing_element #(.DATA_W(8), .ACC_W(32)) dut (
        .clk(clk), .rst(rst), .ce(ce), .a_in(a_in), .b_in(b_in), .valid_in(valid_in),
        .first_in(first_in), .last_in(last_in), .a_out(a_out), .b_out(b_out),
        .valid_out(valid_out), .first_out(first_out), .last_out(last_out),
        .result(result), .sat_o(sat_o));

    int k, x, y, len;
    logic signed [31:0] ref_sum;
    initial begin
        repeat (2) @(posedge clk); #1 rst = 0;
        chk(a_out == 0 && b_out == 0 && valid_out == 0 && result == 0, "reset values");

        a_in = 8'sd5; b_in = -8'sd7; valid_in = 1; first_in = 1; last_in = 1;
        @(posedge clk); #1;
        chk(a_out == 8'sd5 && b_out == -8'sd7, "operands forwarded after 1 cycle");
        chk(valid_out && first_out && last_out, "flags forwarded after 1 cycle");
        chk(result == -32'sd35, "single-beat dot product");

        valid_in = 0; first_in = 0; last_in = 0; a_in = 8'sd99; b_in = 8'sd98;
        @(posedge clk); #1;
        chk(a_out == 8'sd5 && b_out == -8'sd7, "operands hold when valid_in=0 (data gating)");
        chk(!valid_out && !first_out && !last_out, "flags cleared when idle");

        first_in = 1; last_in = 1;
        @(posedge clk); #1;
        chk(!first_out && !last_out, "first/last without valid are not forwarded");
        first_in = 0; last_in = 0;

        for (int t = 0; t < 200; t++) begin
            rnd_range(1, 20, len);
            ref_sum = 0;
            for (k = 0; k < len; k++) begin
                rnd_range(-128, 127, x); rnd_range(-128, 127, y);
                a_in = x; b_in = y; valid_in = 1; first_in = (k == 0); last_in = (k == len - 1);
                ref_sum = ref_sum + x * y;
                @(posedge clk); #1;

                chk(a_out == x[7:0] && b_out == y[7:0] && valid_out, "beat operands forwarded");
                chk(first_out == (k == 0), "first_out marks only the first beat");
                chk(last_out == (k == len - 1), "last_out marks only the last beat");
            end
            valid_in = 0; first_in = 0; last_in = 0;
            chk(result == ref_sum, "random dot product result");
        end

        @(posedge clk); #1;
        a_in = 8'sd1; b_in = 8'sd1; valid_in = 1; first_in = 1; last_in = 1; ce = 0;
        repeat (3) @(posedge clk); #1;
        chk(result == ref_sum && !valid_out, "ce=0 freezes the PE");
        ce = 1;
        @(posedge clk); #1;
        chk(result == 32'sd1 && valid_out, "PE resumes when ce=1");
        finish_test("tb_processing_element");
    end
endmodule
`default_nettype wire
