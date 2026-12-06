

`default_nettype none

module axi_lite_slave #(
    parameter int ADDR_W = 20
) (
    input  wire logic              clk,
    input  wire logic              rst,

    input  wire logic              s_awvalid,
    output logic                   s_awready,
    input  wire logic [ADDR_W-1:0] s_awaddr,
    input  wire logic              s_wvalid,
    output logic                   s_wready,
    input  wire logic [31:0]       s_wdata,
    output logic                   s_bvalid,
    input  wire logic              s_bready,
    output logic      [1:0]        s_bresp,

    input  wire logic              s_arvalid,
    output logic                   s_arready,
    input  wire logic [ADDR_W-1:0] s_araddr,
    output logic                   s_rvalid,
    input  wire logic              s_rready,
    output logic      [31:0]       s_rdata,
    output logic      [1:0]        s_rresp,

    output logic                   bus_req,
    output logic                   bus_we,
    output logic      [ADDR_W-1:0] bus_addr,
    output logic      [31:0]       bus_wdata,
    input  wire logic              bus_ack,
    input  wire logic [31:0]       bus_rdata,
    input  wire logic              bus_err
);
    localparam logic [2:0] ST_IDLE  = 3'd0;
    localparam logic [2:0] ST_WWAIT = 3'd1;
    localparam logic [2:0] ST_BRESP = 3'd2;
    localparam logic [2:0] ST_RWAIT = 3'd3;
    localparam logic [2:0] ST_RRESP = 3'd4;

    logic [2:0] state;
    logic       wr_go;
    logic       rd_go;

    assign wr_go     = (state == ST_IDLE) && s_awvalid && s_wvalid;
    assign rd_go     = (state == ST_IDLE) && !wr_go && s_arvalid;
    assign s_awready = wr_go;
    assign s_wready  = wr_go;
    assign s_arready = rd_go;
    assign s_bvalid  = (state == ST_BRESP);
    assign s_rvalid  = (state == ST_RRESP);

    assign bus_req   = wr_go | rd_go;
    assign bus_we    = wr_go;
    assign bus_addr  = wr_go ? s_awaddr : s_araddr;
    assign bus_wdata = s_wdata;

    always_ff @(posedge clk) begin
        if (rst) begin
            state   <= ST_IDLE;
            s_bresp <= 2'b00;
            s_rresp <= 2'b00;
            s_rdata <= '0;
        end else begin
            case (state)
                ST_IDLE: begin
                    if (wr_go)      state <= ST_WWAIT;
                    else if (rd_go) state <= ST_RWAIT;
                end
                ST_WWAIT: begin
                    if (bus_ack) begin
                        s_bresp <= bus_err ? 2'b10 : 2'b00;
                        state   <= ST_BRESP;
                    end
                end
                ST_BRESP: begin
                    if (s_bready) state <= ST_IDLE;
                end
                ST_RWAIT: begin
                    if (bus_ack) begin
                        s_rdata <= bus_rdata;
                        s_rresp <= bus_err ? 2'b10 : 2'b00;
                        state   <= ST_RRESP;
                    end
                end
                ST_RRESP: begin
                    if (s_rready) state <= ST_IDLE;
                end
                default: state <= ST_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
