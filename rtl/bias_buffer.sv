

`default_nettype none

module bias_buffer #(
    parameter int ACC_W     = 32,
    parameter int DEPTH     = 64,
    parameter     INIT_FILE = ""
) (
    input  wire logic                     clk,
    input  wire logic                     core_sel,
    input  wire logic                     host_we,
    input  wire logic [$clog2(DEPTH)-1:0] host_waddr,
    input  wire logic [ACC_W-1:0]         host_wdata,
    input  wire logic                     core_re,
    input  wire logic [$clog2(DEPTH)-1:0] core_raddr,
    input  wire logic                     host_re,
    input  wire logic [$clog2(DEPTH)-1:0] host_raddr,
    output logic      [ACC_W-1:0]         rdata
);
    sdp_ram #(
        .WIDTH     (ACC_W),
        .DEPTH     (DEPTH),
        .LANES     (1),
        .INIT_FILE (INIT_FILE)
    ) u_ram (
        .clk   (clk),
        .we    (host_we & ~core_sel),
        .wlane (1'b1),
        .waddr (host_waddr),
        .wdata (host_wdata),
        .re    (core_sel ? core_re : host_re),
        .raddr (core_sel ? core_raddr : host_raddr),
        .rdata (rdata)
    );
endmodule

`default_nettype wire
