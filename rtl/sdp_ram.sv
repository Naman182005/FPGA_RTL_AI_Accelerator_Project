

`default_nettype none

module sdp_ram #(
    parameter int    WIDTH     = 32,
    parameter int    DEPTH     = 1024,
    parameter int    LANES     = 4,
    parameter        INIT_FILE = ""
) (
    input  wire logic             clk,

    input  wire logic             we,
    input  wire logic [LANES-1:0] wlane,
    input  wire logic [$clog2(DEPTH)-1:0]    waddr,
    input  wire logic [WIDTH-1:0] wdata,

    input  wire logic             re,
    input  wire logic [$clog2(DEPTH)-1:0]    raddr,
    output logic      [WIDTH-1:0] rdata
);
    localparam int LW = WIDTH / LANES;

    logic [WIDTH-1:0] mem [0:DEPTH-1];

    initial begin
        if (INIT_FILE != "") $readmemh(INIT_FILE, mem);
    end

    always_ff @(posedge clk) begin
        if (we) begin
            for (int l = 0; l < LANES; l++) begin
                if (wlane[l]) mem[waddr][l*LW +: LW] <= wdata[l*LW +: LW];
            end
        end
        if (re) rdata <= mem[raddr];
    end

`ifndef SYNTHESIS
    initial begin
        if (WIDTH % LANES != 0) $fatal(1, "sdp_ram: WIDTH (%0d) must be a multiple of LANES (%0d)", WIDTH, LANES);
    end
`endif
endmodule

`default_nettype wire
