
`timescale 1ns/1ps
module counter #(parameter int W = 4) (
  input  logic clk, input logic rst, input logic en,
  output logic [W-1:0] q
);
  always_ff @(posedge clk) begin
    if (rst) q <= '0;
    else if (en) q <= q + 1'b1;
  end
endmodule

module semantics_tb;
  int errors = 0;
  task automatic check(input logic [63:0] got, input logic [63:0] exp, input int id);
    if (got !== exp) begin
      $display("FAIL check %0d: got %h exp %h", id, got, exp);
      errors = errors + 1;
    end
  endtask

  logic signed [7:0] a, b;
  logic [7:0] ua;
  logic signed [15:0] p;
  logic [15:0] up;
  logic signed [3:0] s4;
  logic [7:0] u8;
  logic [31:0] w32;
  logic [7:0] mem [0:3];
  logic [15:0] vec;
  logic clk = 0, rst = 1, en = 0;
  logic [3:0] q;
  logic signed [31:0] acc;

  counter #(.W(4)) u_cnt (.clk(clk), .rst(rst), .en(en), .q(q));
  always #5 clk = ~clk;

  initial begin
    a = -8'sd3; b = 8'sd5;
    p = a * b;               check({p}, 16'hFFF1, 1);
    ua = 8'd253;
    up = ua * b;             check(up, 16'd1265, 2);
    s4 = -4'sd1; u8 = 8'd0;
    u8 = u8 + s4;            check(u8, 8'd15, 3);
    p = a;                   check({p}, 16'hFFFD, 4);
    p = $signed(ua);         check({p}, 16'hFFFD, 5);
    w32 = {4'hA, 4'h5};      check(w32, 32'hA5, 6);
    w32 = {2{4'hC}};         check(w32, 32'hCC, 7);
    a = -8'sd128;
    p = a >>> 2;             check({p}, 16'hFFE0, 8);
    u8 = 8'h80 >> 3;         check(u8, 8'h10, 9);
    vec = 16'hBEEF;
    check(vec[7:4], 4'hE, 10);
    check(vec[8 +: 4], 4'hE, 11);
    check(vec[15], 1'b1, 12);
    vec[3:0] = 4'h0;         check(vec, 16'hBEE0, 13);
    mem[2] = 8'h5A;          check(mem[2], 8'h5A, 14);
    check((8'd200 + 8'd100) >> 1, 32'd150, 15);
    u8 = (8'd200 + 8'd100) >> 1; check(u8, 8'd22, 16);
    acc = 32'sh7FFFFFFF;
    acc = acc + 1;           check({acc}, 32'h80000000, 17);
    check(-8'sd1 < 8'sd0, 1, 18);
    check(8'hFF < 8'd0, 0, 19);
    check(-8'sd1 < 8'd0, 0, 20);
    check(&4'hF, 1, 21);
    check(^8'b1011_0000, 1, 22);
    check(5 / 2, 2, 23);
    check(-7 / 2, -3, 24);
    case (4'b1010)
      4'b10?0: check(0, 1, 25);
      default: check(1, 1, 25);
    endcase
    casez (4'b1110)
      4'b10??: check(0, 1, 26);
      4'b11??: check(1, 1, 26);
      default: check(0, 1, 26);
    endcase

    repeat (2) @(posedge clk);
    rst <= 0; en <= 1;
    repeat (5) @(posedge clk);
    #1 check(q, 4'd5, 27);
    en <= 0;
    @(posedge clk); #1 check(q, 4'd5, 28);
    if (errors == 0) $display("TEST_RESULT: PASS semantics");
    else $display("TEST_RESULT: FAIL semantics (%0d errors)", errors);
    $finish;
  end
endmodule
