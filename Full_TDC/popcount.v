`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// popcount : pipelined "count the ones" thermometer-to-binary encoder
//
//   Counting ones (instead of finding the last 1) tolerates the bubbles that
//   CARRY4 chains produce (e.g. 111101101000 -> 7). The count is monotonic in
//   time, which is all the code-density calibration needs.
//
//   Stage 0 : groups of 8 bits -> 4-bit counts (one LUT level)
//   Stage 1..L : binary adder tree, one register per level
//   Latency  : LAT = 1 + L clock cycles  (N=384 -> 64 groups -> L=6 -> LAT=7)
// -----------------------------------------------------------------------------
module popcount #(
  parameter integer N = 384
)(
  input  wire               clk,
  input  wire [N-1:0]       din,
  output wire [clog2(N+1)-1:0] count
);
  function integer clog2;
    input integer v;
    integer r;
    begin
      r = 0;
      v = v - 1;
      while (v > 0) begin
        r = r + 1;
        v = v >> 1;
      end
      clog2 = r;
    end
  endfunction

  localparam integer W   = clog2(N+1);
  localparam integer G   = (N + 7) / 8;          // groups of 8
  localparam integer L   = clog2(G);             // adder-tree levels
  localparam integer GP  = 1 << L;               // groups padded to a power of 2
  localparam integer LAT = 1 + L;

  wire [8*GP-1:0] din_p = {{(8*GP-N){1'b0}}, din};

  function [3:0] pc8;
    input [7:0] b;
    begin
      pc8 = b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + b[7];
    end
  endfunction

  reg [W-1:0] s [0:L][0:GP-1];
  integer l, g;

  always @(posedge clk) begin
    for (g = 0; g < GP; g = g + 1)
      s[0][g] <= pc8(din_p[8*g +: 8]);
    for (l = 1; l <= L; l = l + 1)
      for (g = 0; g < (GP >> l); g = g + 1)
        s[l][g] <= s[l-1][2*g] + s[l-1][2*g+1];
  end

  assign count = s[L][0];
endmodule
