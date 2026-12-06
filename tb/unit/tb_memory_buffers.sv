

`timescale 1ns/1ps
`default_nettype none
module tb_memory_buffers;
    int errors = 0;
    `include "tb_util.svh"

    localparam int D = 64;
    logic clk = 0;
    always #5 clk = ~clk;

    logic        core_sel = 0, h_we = 0, c_we = 0, c_re = 0, h_re = 0;
    logic [5:0]  h_waddr = 0, c_waddr = 0, c_raddr = 0, h_raddr = 0;
    logic [1:0]  h_lane = 0;
    logic [7:0]  h_wdata = 0;
    logic [31:0] c_wdata = 0;
    logic [31:0] ib_rdata, ob_rdata, wb_rdata;

    input_buffer #(.DATA_W(8), .LANES(4), .DEPTH(D), .INIT_FILE("data/generated/ifm_init.hex")) u_ib (
        .clk(clk), .core_sel(core_sel), .host_we(h_we), .host_waddr(h_waddr), .host_lane(h_lane),
        .host_wdata(h_wdata), .core_we(c_we), .core_waddr(c_waddr), .core_wdata(c_wdata),
        .core_re(c_re), .core_raddr(c_raddr), .host_re(h_re), .host_raddr(h_raddr), .rdata(ib_rdata));

    output_buffer #(.DATA_W(8), .LANES(4), .DEPTH(D)) u_ob (
        .clk(clk), .core_sel(core_sel), .host_we(h_we), .host_waddr(h_waddr), .host_lane(h_lane),
        .host_wdata(h_wdata), .core_we(c_we), .core_waddr(c_waddr), .core_wdata(c_wdata),
        .core_re(c_re), .core_raddr(c_raddr), .host_re(h_re), .host_raddr(h_raddr), .rdata(ob_rdata));

    weight_buffer #(.DATA_W(8), .LANES(4), .DEPTH(D), .INIT_FILE("data/generated/wgt_init.hex")) u_wb (
        .clk(clk), .core_sel(core_sel), .host_we(h_we), .host_waddr(h_waddr), .host_lane(h_lane),
        .host_wdata(h_wdata), .core_re(c_re), .core_raddr(c_raddr), .host_re(h_re), .host_raddr(h_raddr),
        .rdata(wb_rdata));

    logic        b_we = 0, b_re_c = 0, b_re_h = 0;
    logic [5:0]  b_waddr = 0, b_raddr_c = 0, b_raddr_h = 0;
    logic [31:0] b_wdata = 0, bb_rdata;
    bias_buffer #(.ACC_W(32), .DEPTH(D), .INIT_FILE("data/generated/bias_init.hex")) u_bb (
        .clk(clk), .core_sel(core_sel), .host_we(b_we), .host_waddr(b_waddr), .host_wdata(b_wdata),
        .core_re(b_re_c), .core_raddr(b_raddr_c), .host_re(b_re_h), .host_raddr(b_raddr_h), .rdata(bb_rdata));

    logic [31:0] ifm_ref [0:2047];
    logic [31:0] wgt_ref [0:1023];
    logic [31:0] bias_ref[0:63];
    logic [31:0] sh_ib [0:D-1];
    logic [31:0] sh_ob [0:D-1];
    logic [31:0] sh_wb [0:D-1];
    logic [31:0] sh_ob_m [0:D-1];

    task automatic host_read(input int a);
        h_re = 1; h_raddr = a;
        @(posedge clk); #1;
        h_re = 0;
    endtask

    int a, l, v, op, nzw;
    logic [31:0] rv, prev;
    initial begin
        $readmemh("data/generated/ifm_init.hex",  ifm_ref);
        $readmemh("data/generated/wgt_init.hex",  wgt_ref);
        $readmemh("data/generated/bias_init.hex", bias_ref);
        nzw = 0;
        for (int i = 0; i < 1024; i++) if (wgt_ref[i] != '0) nzw = nzw + 1;
        chk(nzw > 0, "init images loaded (not empty)");
        @(posedge clk); #1;

        for (a = 0; a < D; a++) begin
            host_read(a);
            chk(ib_rdata == ifm_ref[a], "input_buffer $readmemh image");
            chk(wb_rdata == wgt_ref[a], "weight_buffer $readmemh image");
            sh_ib[a] = ifm_ref[a];
            sh_wb[a] = wgt_ref[a];
        end
        for (a = 0; a < D; a++) begin
            b_re_h = 1; b_raddr_h = a; @(posedge clk); #1; b_re_h = 0;
            chk(bb_rdata == bias_ref[a], "bias_buffer $readmemh image");
        end

        h_re = 1; h_raddr = 3; #1;
        prev = ib_rdata;
        @(posedge clk); #1;
        h_re = 0; h_raddr = 9;
        chk(ib_rdata == sh_ib[3], "data appears one cycle after the read");
        @(posedge clk); #1;
        chk(ib_rdata == sh_ib[3], "rdata holds while re=0");

        for (a = 0; a < D; a++) begin sh_ob[a] = 32'h0; sh_ob_m[a] = 32'h0; end
        for (int t = 0; t < 400; t++) begin
            rnd_range(0, D - 1, a); rnd_range(0, 3, l); rnd_range(0, 255, v);
            h_we = 1; h_waddr = a; h_lane = l; h_wdata = v;
            @(posedge clk); #1;
            h_we = 0;
            sh_ib[a][l*8 +: 8] = v;
            sh_wb[a][l*8 +: 8] = v;
            sh_ob[a][l*8 +: 8] = v;
            sh_ob_m[a][l*8 +: 8] = 8'hFF;
        end
        for (a = 0; a < D; a++) begin
            host_read(a);
            chk(ib_rdata == sh_ib[a], "input_buffer after lane writes");
            chk(wb_rdata == sh_wb[a], "weight_buffer after lane writes");
        end

        core_sel = 1;
        for (int t = 0; t < 300; t++) begin
            rnd_range(0, 2, op);
            rnd_range(0, D - 1, a);
            rnd32(rv);
            c_we = (op != 1); c_waddr = a; c_wdata = rv;
            h_we = 1; h_waddr = (a + 1) % D; h_lane = 0; h_wdata = 8'hEE;
            rnd_range(0, D - 1, v);
            c_re = 1; c_raddr = v;
            @(posedge clk); #1;
            chk(ib_rdata == sh_ib[v] || (c_we && a == v), "core read during core write (old data or same-address)");
            if (c_we) begin sh_ib[a] = rv; sh_ob[a] = rv; sh_ob_m[a] = 32'hFFFF_FFFF; end
            c_we = 0; h_we = 0; c_re = 0;
        end
        for (a = 0; a < D; a++) begin
            c_re = 1; c_raddr = a;
            @(posedge clk); #1;
            c_re = 0;
            chk(ib_rdata == sh_ib[a], "input_buffer after core writes");
            chk(wb_rdata == sh_wb[a], "weight_buffer ignores host writes while core_sel=1");
            chk((ob_rdata & sh_ob_m[a]) == (sh_ob[a] & sh_ob_m[a]), "output_buffer after core writes");
        end

        b_we = 1; b_waddr = 5; b_wdata = 32'hDEAD_BEEF;
        @(posedge clk); #1 b_we = 0;
        b_re_c = 1; b_raddr_c = 5; @(posedge clk); #1 b_re_c = 0;
        chk(bb_rdata == bias_ref[5], "bias_buffer ignores host write while core_sel=1");
        core_sel = 0;
        b_we = 1; b_waddr = 5; b_wdata = 32'hDEAD_BEEF;
        @(posedge clk); #1 b_we = 0;
        b_re_h = 1; b_raddr_h = 5; @(posedge clk); #1 b_re_h = 0;
        chk(bb_rdata == 32'hDEAD_BEEF, "bias_buffer host write/readback");
        finish_test("tb_memory_buffers");
    end
endmodule
`default_nettype wire
