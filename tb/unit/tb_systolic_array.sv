

`timescale 1ns/1ps
`default_nettype none
module tb_systolic_array;
    int errors = 0;
    `include "tb_util.svh"

    localparam int MAXK = 40;
    localparam int NT   = 40;

    logic clk = 0, rst = 1, ce = 1;
    always #5 clk = ~clk;

    logic        in_valid = 0, in_first = 0, in_last = 0;
    logic [31:0] a_in = 0, b_in = 0;

    logic signed [7:0] A [0:NT*4*MAXK-1];
    logic signed [7:0] B [0:NT*4*MAXK-1];
    int                KT [0:NT-1];

    logic [4*4*32-1:0] r44;  logic [3:0] rv44; logic [15:0] pv44; logic s44, b44;
    logic [2*3*32-1:0] r23;  logic [1:0] rv23; logic [5:0]  pv23; logic s23, b23;
    logic [4*4*17-1:0] r44s; logic [3:0] rv44s; logic [15:0] pv44s; logic s44s, b44s;

    systolic_array #(.ROWS(4), .COLS(4), .DATA_W(8), .ACC_W(32)) u44 (
        .clk(clk), .rst(rst), .ce(ce), .in_valid(in_valid), .in_first(in_first), .in_last(in_last),
        .a_in(a_in), .b_in(b_in), .res_flat(r44), .row_valid(rv44), .pe_valid(pv44), .sat_any(s44), .busy(b44));
    systolic_array #(.ROWS(2), .COLS(3), .DATA_W(8), .ACC_W(32)) u23 (
        .clk(clk), .rst(rst), .ce(ce), .in_valid(in_valid), .in_first(in_first), .in_last(in_last),
        .a_in(a_in[15:0]), .b_in(b_in[23:0]), .res_flat(r23), .row_valid(rv23), .pe_valid(pv23), .sat_any(s23), .busy(b23));
    systolic_array #(.ROWS(4), .COLS(4), .DATA_W(8), .ACC_W(17)) u44s (
        .clk(clk), .rst(rst), .ce(ce), .in_valid(in_valid), .in_first(in_first), .in_last(in_last),
        .a_in(a_in), .b_in(b_in), .res_flat(r44s), .row_valid(rv44s), .pe_valid(pv44s), .sat_any(s44s), .busy(b44s));

    function automatic logic signed [63:0] ref_c(input int t, input int i, input int j, input int accw);
        logic signed [63:0] s, mx, mn;
        mx = (64'sd1 <<< (accw - 1)) - 1;
        mn = -(64'sd1 <<< (accw - 1));
        s = 0;
        for (int k = 0; k < KT[t]; k++) begin
            s = s + A[(t*4+i)*MAXK+k] * B[(t*MAXK+k)*4+j];
            if (s > mx) s = mx;
            if (s < mn) s = mn;
        end
        ref_c = s;
    endfunction

    int t44 = 0, t23 = 0, t44s = 0, rowc44 = 0, rowc23 = 0, rowc44s = 0, nsat = 0;
    always @(posedge clk) begin
        if (!rst) begin
            for (int i = 0; i < 4; i++)
                if (rv44[i]) begin
                    for (int j = 0; j < 4; j++) begin
                        checks = checks + 1;
                        if ($signed(r44[(i*4+j)*32 +: 32]) != ref_c(t44, i, j, 32)) begin
                            errors = errors + 1;
                            if (errors < 10) $display("FAIL 4x4 tile %0d C[%0d][%0d]=%0d exp %0d", t44, i, j,
                                                      $signed(r44[(i*4+j)*32 +: 32]), ref_c(t44, i, j, 32));
                        end
                    end
                    if (i == 3) t44 = t44 + 1;
                    rowc44 = rowc44 + 1;
                end
            for (int i = 0; i < 2; i++)
                if (rv23[i]) begin
                    for (int j = 0; j < 3; j++) begin
                        checks = checks + 1;
                        if ($signed(r23[(i*3+j)*32 +: 32]) != ref_c(t23, i, j, 32)) begin
                            errors = errors + 1;
                            if (errors < 10) $display("FAIL 2x3 tile %0d C[%0d][%0d]", t23, i, j);
                        end
                    end
                    if (i == 1) t23 = t23 + 1;
                    rowc23 = rowc23 + 1;
                end
            for (int i = 0; i < 4; i++)
                if (rv44s[i]) begin
                    for (int j = 0; j < 4; j++) begin
                        checks = checks + 1;
                        if ($signed(r44s[(i*4+j)*17 +: 17]) != ref_c(t44s, i, j, 17)) begin
                            errors = errors + 1;
                            if (errors < 10) $display("FAIL 4x4/17b tile %0d C[%0d][%0d]=%0d exp %0d", t44s, i, j,
                                                      $signed(r44s[(i*4+j)*17 +: 17]), ref_c(t44s, i, j, 17));
                        end
                    end
                    if (i == 3) t44s = t44s + 1;
                    rowc44s = rowc44s + 1;
                end
            if (s44s) nsat = nsat + 1;

            if ((rv44 & (rv44 - 4'd1)) != 0) begin
                errors = errors + 1;
                $display("FAIL row_valid not one-hot: %b", rv44);
            end
        end
    end

    int x, mode, S, t0, lat, nt_done;
    logic [31:0] r;

    task automatic make_tile(input int t, input int k_len, input int m);
        KT[t] = k_len;
        for (int k = 0; k < k_len; k++) begin
            for (int i = 0; i < 4; i++) begin
                rnd_range(-128, 127, x);
                if (m == 1) x = (i % 2) ? -128 : 127;
                if (m == 2) x = -128;
                A[(t*4+i)*MAXK+k] = x;
            end
            for (int j = 0; j < 4; j++) begin
                rnd_range(-128, 127, x);
                if (m == 1) x = (j % 2) ? 127 : -128;
                if (m == 2) x = -128;
                B[(t*MAXK+k)*4+j] = x;
            end
        end
    endtask

    task automatic issue_tile(input int t, input int S);
        for (int c = 0; c < S; c++) begin
            if (c < KT[t]) begin
                in_valid = 1; in_first = (c == 0); in_last = (c == KT[t] - 1);
                for (int i = 0; i < 4; i++) a_in[i*8 +: 8] = A[(t*4+i)*MAXK+c];
                for (int j = 0; j < 4; j++) b_in[j*8 +: 8] = B[(t*MAXK+c)*4+j];
            end else begin
                in_valid = 0; in_first = 0; in_last = 0;
            end
            @(posedge clk); #1;
        end
        in_valid = 0; in_first = 0; in_last = 0;
    endtask

    initial begin
        repeat (2) @(posedge clk); #1 rst = 0;

        make_tile(0, 5, 0);
        t0 = $time;
        issue_tile(0, 5);
        while (!rv44[0]) @(negedge clk);
        lat = ($time - t0) / 10;
        $display("CHECK latency first beat -> row_valid[0] = %0d cycles (K=5, COLS=4)", lat);
        chk(lat == 5 + 4 - 1, "row 0 results valid K+COLS-1 cycles after the first beat");
        repeat (12) @(posedge clk); #1;

        for (int t = 1; t < NT; t++) begin
            rnd_range(0, 9, mode);
            rnd_range(1, MAXK, x);
            if (t < 4) x = t;
            make_tile(t, x, (mode == 0) ? 1 : ((mode == 1) ? 2 : 0));
        end

        for (int t = 1; t < NT; t++) begin
            S = KT[t];
            if (t + 1 < NT && S < 4 + KT[t] - KT[t+1]) S = 4 + KT[t] - KT[t+1];
            if (S < 4) S = 4;
            issue_tile(t, S);
        end
        repeat (20) @(posedge clk); #1;

        make_tile(0, 8, 0);
        KT[0] = 8;
        t44 = 0; t23 = 0; t44s = 0;
        for (int c = 0; c < 8; c++) begin
            in_valid = 1; in_first = (c == 0); in_last = (c == 7);
            for (int i = 0; i < 4; i++) a_in[i*8 +: 8] = A[(0*4+i)*MAXK+c];
            for (int j = 0; j < 4; j++) b_in[j*8 +: 8] = B[(0*MAXK+c)*4+j];
            @(posedge clk); #1;
            ce = 0;
            repeat (3) @(posedge clk); #1;
            ce = 1;
        end
        in_valid = 0; in_first = 0; in_last = 0;
        repeat (20) @(posedge clk); #1;
        chk(t44 == 1 && t23 == 1 && t44s == 1, "tile completed correctly with ce gating");
        chk(!b44 && !b23 && !b44s, "array idle after drain");

        $display("CHECK rows checked: 4x4=%0d 2x3=%0d 4x4/17b=%0d, saturation cycles=%0d", rowc44, rowc23, rowc44s, nsat);
        chk(rowc44 == 4 * (NT + 1), "all 4x4 result rows observed");
        chk(rowc23 == 2 * (NT + 1), "all 2x3 result rows observed");
        chk(nsat > 0, "17-bit instance saturated at least once");
        finish_test("tb_systolic_array");
    end
endmodule
`default_nettype wire
