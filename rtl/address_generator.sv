

`default_nettype none

module address_generator #(
    parameter int WA_W  = 10,
    parameter int IA_W  = 11,
    parameter int DIM_W = 16
) (
    input  wire logic             clk,
    input  wire logic             rst,
    input  wire logic             ce,

    input  wire logic             start,
    input  wire logic [DIM_W-1:0] k_len,
    input  wire logic [DIM_W-1:0] slot_len,
    input  wire logic [WA_W-1:0]  w_base,
    input  wire logic [IA_W-1:0]  i_base,
    input  wire logic [DIM_W-1:0] i_stride,
    output logic                  ready,
    output logic                  active,

    output logic                  rd_en,
    output logic      [WA_W-1:0]  w_addr,
    output logic      [IA_W-1:0]  i_addr,

    output logic                  s_valid,
    output logic                  s_first,
    output logic                  s_last
);
    logic             busy;
    logic [DIM_W-1:0] cnt;
    logic [DIM_W-1:0] klen_q;
    logic [DIM_W-1:0] slot_q;
    logic [DIM_W-1:0] stride_q;
    logic             issue;
    logic             slot_end;

    assign issue    = busy && (cnt < klen_q);
    assign slot_end = busy && (cnt == slot_q - 1'b1);
    assign ready    = !busy || slot_end;
    assign rd_en    = issue && ce;
    assign active   = busy || s_valid;

    always_ff @(posedge clk) begin
        if (rst) begin
            busy     <= 1'b0;
            cnt      <= '0;
            klen_q   <= '0;
            slot_q   <= '0;
            stride_q <= '0;
            w_addr   <= '0;
            i_addr   <= '0;
            s_valid  <= 1'b0;
            s_first  <= 1'b0;
            s_last   <= 1'b0;
        end else if (ce) begin
            s_valid <= issue;
            s_first <= issue && (cnt == '0);
            s_last  <= issue && (cnt == klen_q - 1'b1);
            if (start && ready) begin
                busy     <= 1'b1;
                cnt      <= '0;
                klen_q   <= k_len;
                slot_q   <= slot_len;
                stride_q <= i_stride;
                w_addr   <= w_base;
                i_addr   <= i_base;
            end else if (busy) begin
                if (slot_end) busy <= 1'b0;
                cnt <= cnt + 1'b1;
                if (issue) begin
                    w_addr <= w_addr + 1'b1;
                    i_addr <= i_addr + stride_q[IA_W-1:0];
                end
            end
        end
    end
endmodule

`default_nettype wire
