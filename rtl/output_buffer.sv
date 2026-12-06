

`default_nettype none

module output_buffer #(
    parameter int    DATA_W    = 8,
    parameter int    LANES     = 4,
    parameter int    DEPTH     = 1024,
    parameter        INIT_FILE = ""
) (
    input  wire logic              clk,
    input  wire logic              core_sel,

    input  wire logic              host_we,
    input  wire logic [$clog2(DEPTH)-1:0]     host_waddr,
    input  wire logic [((LANES > 1) ? $clog2(LANES) : 1)-1:0] host_lane,
    input  wire logic [DATA_W-1:0] host_wdata,

    input  wire logic             core_we,
    input  wire logic [$clog2(DEPTH)-1:0]    core_waddr,
    input  wire logic [LANES*DATA_W-1:0] core_wdata,

    input  wire logic              core_re,
    input  wire logic [$clog2(DEPTH)-1:0]     core_raddr,
    input  wire logic              host_re,
    input  wire logic [$clog2(DEPTH)-1:0]     host_raddr,
    output logic      [LANES*DATA_W-1:0] rdata
);
    localparam int WIDTH = LANES * DATA_W;
    localparam int AW    = $clog2(DEPTH);

    logic             we;
    logic [LANES-1:0] wlane;
    logic [$clog2(DEPTH)-1:0]    waddr;
    logic [WIDTH-1:0] wdata;
    logic [LANES-1:0] host_lane_oh;

    assign host_lane_oh = {{(LANES-1){1'b0}}, 1'b1} << host_lane;
    assign we    = core_sel ? core_we    : host_we;
    assign wlane = core_sel ? {LANES{1'b1}} : host_lane_oh;
    assign waddr = core_sel ? core_waddr : host_waddr;
    assign wdata = core_sel ? core_wdata : {LANES{host_wdata}};

    sdp_ram #(
        .WIDTH     (WIDTH),
        .DEPTH     (DEPTH),
        .LANES     (LANES),
        .INIT_FILE (INIT_FILE)
    ) u_ram (
        .clk   (clk),
        .we    (we),
        .wlane (wlane),
        .waddr (waddr),
        .wdata (wdata),
        .re    (core_sel ? core_re : host_re),
        .raddr (core_sel ? core_raddr : host_raddr),
        .rdata (rdata)
    );
endmodule

`default_nettype wire
