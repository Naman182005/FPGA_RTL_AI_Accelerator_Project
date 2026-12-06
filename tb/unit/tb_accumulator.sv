

`timescale 1ns/1ps
`default_nettype none
module tb_accumulator;
    int errors = 0;
    `include "tb_util.svh"

    logic clk = 0, rst = 1, ce = 1, valid = 0, first = 0, last = 0;
    logic signed [15:0] in;
    logic signed [31:0] acc32, res32;
    logic signed [16:0] acc17, res17;
    logic sat32, sat17;
    always #5 clk = ~clk;

    accumulator #(.IN_W(16), .ACC_W(32)) u32 (.clk(clk), .rst(rst), .ce(ce), .valid(valid), .first(first),
        .last(last), .in(in), .acc(acc32), .result(res32), .sat_o(sat32));
    accumulator #(.IN_W(16), .ACC_W(17)) u17 (.clk(clk), .rst(rst), .ce(ce), .valid(valid), .first(first),
        .last(last), .in(in), .acc(acc17), .result(res17), .sat_o(sat17));

    logic signed [63:0] r32, r17, rres32, rres17;
    logic               rsat32, rsat17;

    function automatic logic signed [63:0] satw(input logic signed [63:0] v, input int w);
        logic signed [63:0] mx, mn;
        mx = (64'sd1 <<< (w - 1)) - 1;
        mn = -(64'sd1 <<< (w - 1));
        if (v > mx) satw = mx;
        else if (v < mn) satw = mn;
        else satw = v;
    endfunction

    task automatic beat(input logic f, input logic l, input logic signed [15:0] x);
        logic signed [63:0] s;
        @(posedge clk); #1;
        valid = 1; first = f; last = l; in = x;
        s = (f ? 64'sd0 : r32) + x;  rsat32 = (satw(s, 32) != s); r32 = satw(s, 32);
        s = (f ? 64'sd0 : r17) + x;  rsat17 = (satw(s, 17) != s); r17 = satw(s, 17);
        if (l) begin rres32 = r32; rres17 = r17; end
        @(posedge clk); #1;
        valid = 0; first = 0; last = 0;
        chk(acc32 == r32[31:0], "acc32 matches reference");
        chk(acc17 == r17[16:0], "acc17 matches reference");
        chk(res32 == rres32[31:0], "result32 matches reference");
        chk(res17 == rres17[16:0], "result17 matches reference");
        chk(sat32 == rsat32, "sat32 pulse");
        chk(sat17 == rsat17, "sat17 pulse");
    endtask

    int len, x, y, nsat;
    logic [31:0] rv;
    initial begin
        r32 = 0; r17 = 0; rres32 = 0; rres17 = 0;
        repeat (2) @(posedge clk); #1 rst = 0;
        chk(acc32 == 0 && res32 == 0 && sat32 == 0, "reset values");

        beat(1, 0, 16'sd16384); beat(0, 0, 16'sd16384); beat(0, 0, -16'sd16256); beat(0, 1, 16'sd1);
        chk(res32 == 32'sd16513, "directed sum 16384+16384-16256+1");

        beat(1, 0, 16'sd16384); beat(0, 0, 16'sd16384); beat(0, 0, 16'sd16384); beat(0, 0, 16'sd16384);
        chk(acc17 == 17'sd65535, "17-bit positive saturation to 65535");
        beat(0, 1, -16'sd1);
        chk(res17 == 17'sd65534, "continues from saturated value");

        beat(1, 0, -16'sd16384); beat(0, 0, -16'sd16384); beat(0, 0, -16'sd16384); beat(0, 0, -16'sd16384);
        beat(0, 1, -16'sd16384);
        chk(res17 == -17'sd65536, "17-bit negative saturation to -65536");

        nsat = 0;
        for (int t = 0; t < 300; t++) begin
            rnd_range(1, 12, len);
            for (int k = 0; k < len; k++) begin
                rnd_range(-128, 127, x);
                rnd32(rv);

                if (rv[0]) x = rv[1] ? 16384 : -16384;
                else begin
                    rnd_range(-128, 127, y);
                    x = x * y;
                end
                beat(k == 0, k == len - 1, x);
                if (sat17) nsat = nsat + 1;
            end
        end
        $display("CHECK random streams: 300 dot products, %0d saturation events on the 17-bit instance", nsat);
        chk(nsat > 0, "random test exercised saturation");

        beat(1, 1, 16'sd123);
        beat(1, 0, 16'sd7);
        chk(res32 == 32'sd123, "result held while next accumulation runs");

        @(posedge clk); #1;
        ce = 0; valid = 1; first = 1; last = 1; in = 16'sd999;
        repeat (3) @(posedge clk); #1;
        chk(acc32 == 32'sd7 && res32 == 32'sd123, "ce=0 freezes accumulator");
        ce = 1; valid = 0; first = 0; last = 0;

        @(posedge clk); #1 rst = 1;
        @(posedge clk); #1 rst = 0;
        chk(acc32 == 0 && res32 == 0, "synchronous reset clears state");
        finish_test("tb_accumulator");
    end
endmodule
`default_nettype wire
