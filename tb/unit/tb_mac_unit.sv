
`timescale 1ns/1ps
`default_nettype none
module tb_mac_unit;
    int errors = 0;
    `include "tb_util.svh"

    logic              en;
    logic signed [7:0] a, b;
    logic signed [15:0] p_iso, p_noiso;
    logic signed [15:0] ref_p;

    mac_unit #(.DATA_W(8), .OPERAND_ISOLATION(1'b1)) u_iso   (.en(en), .a(a), .b(b), .prod(p_iso));
    mac_unit #(.DATA_W(8), .OPERAND_ISOLATION(1'b0)) u_noiso (.en(en), .a(a), .b(b), .prod(p_noiso));

    logic signed [3:0] a4, b4;
    logic signed [7:0] p4;
    mac_unit #(.DATA_W(4)) u_4 (.en(1'b1), .a(a4), .b(b4), .prod(p4));

    int n_exh;
    initial begin

        en = 1'b1;
        n_exh = 0;
        for (int i = -128; i <= 127; i++) begin
            for (int j = -128; j <= 127; j++) begin
                a = i; b = j;
                #1;
                ref_p = i * j;
                checks = checks + 1;
                if (p_iso !== ref_p || p_noiso !== ref_p) begin
                    errors = errors + 1;
                    if (errors < 10) $display("FAIL %0d * %0d = %0d / %0d (expected %0d)", i, j, p_iso, p_noiso, ref_p);
                end
                n_exh = n_exh + 1;
            end
        end
        $display("CHECK exhaustive 8x8 signed products: %0d combinations", n_exh);
        a = -128; b = -128; #1;
        chk(p_iso == 16'sd16384, "max magnitude product -128*-128 = 16384");
        a = 127; b = -128; #1;
        chk(p_iso == -16'sd16256, "127*-128 = -16256");

        en = 1'b0; a = 8'sd77; b = -8'sd3; #1;
        chk(p_iso == 16'sd0, "operand isolation: en=0 -> product 0");
        chk(p_noiso == -16'sd231, "no isolation: en=0 -> product still computed");

        for (int i = -8; i <= 7; i++)
            for (int j = -8; j <= 7; j++) begin
                a4 = i; b4 = j; #1;
                chk(p4 == i * j, "DATA_W=4 product");
            end
        finish_test("tb_mac_unit");
    end
endmodule
`default_nettype wire
