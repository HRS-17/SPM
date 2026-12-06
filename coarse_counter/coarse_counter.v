`timescale 1ns/1ps
// Free-running coarse counter.
//   One count = one clock period (4 ns at clk_250, 8 ns at clk_125).
//   32 bits at 250 MHz wraps after 2^32 * 4 ns = 17.18 s. Differences are
//   taken modulo 2^W, so a wrap between start and stop is harmless as long
//   as the interval is shorter than one full wrap.
module coarse_counter #(
  parameter integer W = 32
)(
  input  wire         clk,
  input  wire         rst,      // synchronous, active high
  output reg  [W-1:0] count = {W{1'b0}}
);
  always @(posedge clk)
    if (rst) count <= {W{1'b0}};
    else     count <= count + 1'b1;
endmodule
