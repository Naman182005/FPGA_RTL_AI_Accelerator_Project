
`timescale 1ns/1ps
`default_nettype none
module tb_activation_relu;
    int errors = 0;
    `include "tb_util.svh"

    logic clk = 0, rst = 1, ce = 1, in_valid = 0;
    logic signed [7:0] in = 0, zp = 0, clip = 0;
    logic [1:0] mode = 0;
    logic out_valid;
    logic signed [7:0] out;
    always #5 clk = ~clk;

    activation_relu #(.DATA_W(8)) dut (.clk(clk), .rst(rst), .ce(ce), .in_valid(in_valid), .in(in),
        .mode(mode), .zp(zp), .clip(clip), .out_valid(out_valid), .out(out));

    function automatic int ref_act(input int x, input int m, input int z, input int c);
        int y;
        y = x;
        if (m == 1 || m == 2) y = (x < z) ? z : x;
        if (m == 2 && y > c) y = c;
        ref_act = y;
    endfunction

    int zps [0:2];
    int clips [0:2];
    initial begin
        zps[0] = 0; zps[1] = -10; zps[2] = 25;
        clips[0] = 127; clips[1] = 6; clips[2] = 60;
        repeat (2) @(posedge clk); #1 rst = 0;
        chk(!out_valid && out == 0, "reset values");
        for (int m = 0; m < 4; m++)
            for (int zi = 0; zi < 3; zi++)
                for (int x = -128; x <= 127; x++) begin
                    mode = m; zp = zps[zi]; clip = clips[zi]; in = x; in_valid = 1;
                    @(posedge clk); #1;
                    chk(out_valid, "out_valid one cycle after in_valid");
                    chk(out == ref_act(x, m, zps[zi], clips[zi]), "activation output");
                end

        in = 8'sd50; mode = 0; in_valid = 1;
        @(posedge clk); #1;
        in_valid = 0; in = -8'sd3;
        @(posedge clk); #1;
        chk(!out_valid && out == 8'sd50, "output register holds when in_valid=0");
        ce = 0; in_valid = 1;
        @(posedge clk); #1;
        chk(!out_valid && out == 8'sd50, "ce=0 freezes the stage");
        finish_test("tb_activation_relu");
    end
endmodule
`default_nettype wire
