

`default_nettype none

module reset_controller #(
    parameter int SYNC_STAGES = 2,
    parameter int HOLD_CYCLES = 4
) (
    input  wire logic clk,
    input  wire logic rst_n_in,
    input  wire logic soft_rst,
    output logic      rst_sys,
    output logic      rst_core
);
    localparam int CW = (HOLD_CYCLES > 1) ? $clog2(HOLD_CYCLES + 1) : 1;

    logic [SYNC_STAGES-1:0] sync_q = '0;
    logic [CW-1:0]          hold_cnt = '0;
    logic                   rst_sys_q = 1'b1;
    logic [CW-1:0]          soft_cnt;

    always_ff @(posedge clk) begin
        sync_q <= {sync_q[SYNC_STAGES-2:0], rst_n_in};
    end

    always_ff @(posedge clk) begin
        if (!sync_q[SYNC_STAGES-1]) begin
            hold_cnt  <= '0;
            rst_sys_q <= 1'b1;
        end else if (hold_cnt != HOLD_CYCLES[CW-1:0]) begin
            hold_cnt  <= hold_cnt + 1'b1;
            rst_sys_q <= 1'b1;
        end else begin
            rst_sys_q <= 1'b0;
        end
    end

    always_ff @(posedge clk) begin
        if (rst_sys_q) begin
            soft_cnt <= '0;
        end else if (soft_rst) begin
            soft_cnt <= HOLD_CYCLES[CW-1:0];
        end else if (soft_cnt != '0) begin
            soft_cnt <= soft_cnt - 1'b1;
        end
    end

    assign rst_sys  = rst_sys_q;
    assign rst_core = rst_sys_q | (soft_cnt != '0);

`ifndef SYNTHESIS
    initial begin
        if (SYNC_STAGES < 2) $fatal(1, "reset_controller: SYNC_STAGES must be >= 2");
        if (HOLD_CYCLES < 1) $fatal(1, "reset_controller: HOLD_CYCLES must be >= 1");
    end
`endif
endmodule

`default_nettype wire
