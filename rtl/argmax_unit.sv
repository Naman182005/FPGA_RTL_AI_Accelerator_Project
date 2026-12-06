

`default_nettype none

module argmax_unit #(
    parameter int COLS   = 4,
    parameter int DATA_W = 8,
    parameter int DIM_W  = 16,
    parameter int OA_W   = 11
) (
    input  wire logic                     clk,
    input  wire logic                     rst,
    input  wire logic                     ce,
    input  wire logic                     enable,
    input  wire logic                     in_valid,
    input  wire logic [DIM_W-1:0]         in_o,
    input  wire logic [COLS*DATA_W-1:0]   in_data,
    input  wire logic                     in_done,
    input  wire logic [OA_W-1:0]          in_addr,
    output logic                          wr_en,
    output logic      [OA_W-1:0]          wr_addr,
    output logic      [COLS*DATA_W-1:0]   wr_data
);
    logic signed [DATA_W-1:0] best [0:COLS-1];
    logic        [DATA_W-1:0] idx  [0:COLS-1];
    logic                     pending;
    logic [OA_W-1:0]          addr_q;

    always_ff @(posedge clk) begin
        if (rst) begin
            pending <= 1'b0;
            addr_q  <= '0;
            for (int c = 0; c < COLS; c++) begin
                best[c] <= '0;
                idx[c]  <= '0;
            end
        end else if (ce) begin
            pending <= enable && in_done;
            if (enable && in_done) addr_q <= in_addr;
            if (enable && in_valid) begin
                for (int c = 0; c < COLS; c++) begin
                    if ((in_o == '0) || ($signed(in_data[c*DATA_W +: DATA_W]) > best[c])) begin
                        best[c] <= in_data[c*DATA_W +: DATA_W];
                        idx[c]  <= in_o[DATA_W-1:0];
                    end
                end
            end
        end
    end

    assign wr_en   = pending;
    assign wr_addr = addr_q;
    generate
        for (genvar c = 0; c < COLS; c = c + 1) begin : g_out
            assign wr_data[c*DATA_W +: DATA_W] = idx[c];
        end
    endgenerate
endmodule

`default_nettype wire
