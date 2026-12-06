

`timescale 1ns/1ps
`default_nettype none
module tb_activity;
    int errors = 0;
    `include "tb_util.svh"

    localparam int ROWS = 4, COLS = 4, DATA_W = 8, ACC_W = 32, K = 16, NT = 48;
`ifdef OPISO_OFF
    localparam bit OPISO = 1'b0;
`else
    localparam bit OPISO = 1'b1;
`endif

    logic clk = 0, rst = 1, ce = 1, in_valid = 0, in_first = 0, in_last = 0;
    logic [ROWS*DATA_W-1:0] a_in = '0;
    logic [COLS*DATA_W-1:0] b_in = '0;
    logic [ROWS*COLS*ACC_W-1:0] res_flat;
    logic [ROWS-1:0] row_valid;
    logic [ROWS*COLS-1:0] pe_valid;
    logic sat_any, busy;

    always #5 clk = ~clk;

    systolic_array #(.ROWS(ROWS), .COLS(COLS), .DATA_W(DATA_W), .ACC_W(ACC_W), .OPERAND_ISOLATION(OPISO)) dut (
        .clk(clk), .rst(rst), .ce(ce), .in_valid(in_valid), .in_first(in_first), .in_last(in_last),
        .a_in(a_in), .b_in(b_in), .res_flat(res_flat), .row_valid(row_valid), .pe_valid(pe_valid),
        .sat_any(sat_any), .busy(busy));

    logic [31:0] csum = 0;
    int nrows = 0;
    always @(posedge clk) begin
        if (!rst && ce) begin
            for (int i = 0; i < ROWS; i++) begin
                if (row_valid[i]) begin
                    nrows = nrows + 1;
                    for (int j = 0; j < COLS; j++)
                        csum = (csum * 32'd31) ^ res_flat[(i*COLS+j)*ACC_W +: ACC_W];
                end
            end
        end
    end

    logic [31:0] x;
    int t, k, g, phase, mark_dense, mark_sparse, mark_end;

    task automatic stream(input int slot);
        for (t = 0; t < NT; t++) begin
            for (k = 0; k < K; k++) begin
                rnd32(x); a_in = x;
                rnd32(x); b_in = x;
                in_valid = 1; in_first = (k == 0); in_last = (k == K - 1);
                @(posedge clk); #1;
            end
            in_valid = 0; in_first = 0; in_last = 0;
            for (g = K; g < slot; g++) begin @(posedge clk); #1; end
        end
        while (busy) begin @(posedge clk); #1; end
        repeat (4) @(posedge clk); #1;
    endtask

    initial begin
        rng_seed(32'h0A55_1234);
        $dumpfile("activity.vcd");
        $dumpvars(0, tb_activity);
        repeat (3) @(posedge clk); #1 rst = 0;
        @(posedge clk); #1;
        $display("PHASE dense start %0t", $time);
        stream(K);
        $display("PHASE sparse start %0t", $time);
        stream(2 * K);
        $display("PHASE end %0t", $time);
        chk(nrows == 2 * NT * ROWS, "every tile produced ROWS result rows");
        chk(!sat_any, "no saturation in the activity workload");
        $display("CHECKSUM %08h rows=%0d opiso=%0d", csum, nrows, OPISO);
        finish_test("tb_activity");
    end
endmodule
`default_nettype wire
