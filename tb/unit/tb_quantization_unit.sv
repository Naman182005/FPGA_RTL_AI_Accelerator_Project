

`timescale 1ns/1ps
`default_nettype none
module tb_quantization_unit;
    int errors = 0;
    `include "tb_util.svh"
    `include "quant_vectors.svh"

    logic clk = 0, rst = 1, ce = 1, in_valid = 0;
    logic signed [31:0] acc = 0;
    logic [15:0] mult = 0;
    logic [5:0]  shift = 0;
    logic signed [7:0] zp = 0;
    logic out_valid, sat_o;
    logic signed [7:0] out;
    always #5 clk = ~clk;

    quantization_unit #(.DATA_W(8), .ACC_W(32), .MULT_W(16), .SHIFT_W(6)) dut (
        .clk(clk), .rst(rst), .ce(ce), .in_valid(in_valid), .acc(acc), .mult(mult), .shift(shift), .zp(zp),
        .out_valid(out_valid), .out(out), .sat_o(sat_o));

    logic [79:0] vec [0:N_QVEC-1];
    int  sent, recv, nclip, pass_no;

    always @(posedge clk) begin
        if (!rst && ce && out_valid) begin
            checks = checks + 1;
            if (out !== vec[recv][15:8] || sat_o !== vec[recv][0]) begin
                errors = errors + 1;
                if (errors < 10)
                    $display("FAIL vec %0d: acc=%0d M0=%0d sh=%0d zp=%0d -> got %0d/%0d expected %0d/%0d", recv,
                             $signed(vec[recv][79:48]), vec[recv][47:32], vec[recv][31:24], $signed(vec[recv][23:16]),
                             out, sat_o, $signed(vec[recv][15:8]), vec[recv][0]);
            end
            if (sat_o) nclip = nclip + 1;
            recv = recv + 1;
        end
    end

    int lat, r, nz;
    initial begin
        $readmemh("data/generated/quant_vectors.hex", vec);
        nz = 0;
        for (int i = 0; i < N_QVEC; i++) if (vec[i] != '0) nz = nz + 1;
        chk(nz > N_QVEC / 2, "quant_vectors.hex loaded (not empty)");
        repeat (2) @(posedge clk); #1 rst = 0;
        chk(!out_valid && out == 0, "reset values");

        recv = 0; nclip = 0;
        acc = vec[0][79:48]; mult = vec[0][47:32]; shift = vec[0][29:24]; zp = vec[0][23:16]; in_valid = 1;
        @(posedge clk); #1 in_valid = 0;
        lat = 1;
        while (!out_valid) begin @(posedge clk); #1 lat = lat + 1; end
        chk(lat == 2, "pipeline latency is 2 cycles");
        @(posedge clk); #1;
        recv = 0;

        for (pass_no = 0; pass_no < 2; pass_no++) begin
            recv = 0;
            for (sent = 0; sent < N_QVEC; sent++) begin
                acc = vec[sent][79:48]; mult = vec[sent][47:32]; shift = vec[sent][29:24]; zp = vec[sent][23:16];
                in_valid = 1;
                if (pass_no == 1) begin rnd_range(0, 3, r); ce = (r != 0); end
                @(posedge clk); #1;
                while (!ce) begin ce = 1; @(posedge clk); #1; end
            end
            in_valid = 0; ce = 1;
            repeat (4) @(posedge clk); #1;
            chk(recv == N_QVEC, "all vectors produced exactly one output");
            $display("CHECK pass %0d: %0d vectors, %0d clipped outputs", pass_no, recv, nclip);
            nclip = 0;
        end
        finish_test("tb_quantization_unit");
    end
endmodule
`default_nettype wire
