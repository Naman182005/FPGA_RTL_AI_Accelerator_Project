

`default_nettype none

module sync_fifo #(
    parameter int WIDTH = 32,
    parameter int DEPTH = 8
) (
    input  wire logic             clk,
    input  wire logic             rst,
    input  wire logic             ce,
    input  wire logic             push,
    input  wire logic [WIDTH-1:0] din,
    input  wire logic             pop,
    output logic      [WIDTH-1:0] dout,
    output logic                  empty,
    output logic                  full,
    output logic                  overflow,
    output logic                  underflow
);
    localparam int PW = $clog2(DEPTH);

    logic [WIDTH-1:0] mem [0:DEPTH-1];
    logic [PW:0]      wptr;
    logic [PW:0]      rptr;

    assign empty = (wptr == rptr);
    assign full  = (wptr[PW-1:0] == rptr[PW-1:0]) && (wptr[PW] != rptr[PW]);
    assign dout  = mem[rptr[PW-1:0]];

    always_ff @(posedge clk) begin
        if (rst) begin
            wptr      <= '0;
            rptr      <= '0;
            overflow  <= 1'b0;
            underflow <= 1'b0;
        end else if (ce) begin
            if (push) begin
                if (!full) begin
                    mem[wptr[PW-1:0]] <= din;
                    wptr <= wptr + 1'b1;
                end else begin
                    overflow <= 1'b1;
                end
            end
            if (pop) begin
                if (!empty) rptr <= rptr + 1'b1;
                else        underflow <= 1'b1;
            end
        end
    end

`ifndef SYNTHESIS
    initial begin
        if (DEPTH < 2 || (DEPTH & (DEPTH - 1)) != 0) $fatal(1, "sync_fifo: DEPTH must be a power of two >= 2");
    end
`endif
endmodule

`default_nettype wire
