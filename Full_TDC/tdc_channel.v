`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tdc_channel : one complete TDC input = fine delay line + event detector +
//               coarse timestamp.
//
//   q1 (in tdl_chain) -> q2 (metastability stage) -> popcount
//   event : tap 0 went 0 -> 1 between two clock edges  (q2[0] & ~q2_prev)
//   fine  : number of taps the hit travelled at that edge
//   coarse: value of the shared coarse counter at that edge
//
//   Hit time (in this channel's own reference):
//       t_hit = coarse * T_clk - t(fine)
//   with t(fine) = fine * tau (linear) or from the code-density table.
// -----------------------------------------------------------------------------
module tdc_channel #(
  parameter integer NC = 96
)(
  input  wire                  clk,
  input  wire                  hit,
  input  wire [31:0]           coarse,      // shared free-running counter
  output wire                  valid,       // one-cycle event pulse (pipelined)
  output wire [31:0]           ts_coarse,   // coarse stamp of that event
  output wire [15:0]           fine         // ones count of that event
);
  localparam integer N = 4*NC;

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
  localparam integer LAT = 1 + clog2((N + 7) / 8);   // must match popcount

  wire [N-1:0] q1;
  tdl_chain #(.NC(NC)) u_tdl (.clk(clk), .hit(hit), .q1(q1));

  reg [N-1:0] q2 = 0;
  reg         q2_prev = 1'b0;
  always @(posedge clk) begin
    q2      <= q1;
    q2_prev <= q2[0];
  end
  wire ev = q2[0] & ~q2_prev;

  wire [W-1:0] cnt;
  popcount #(.N(N)) u_pc (.clk(clk), .din(q2), .count(cnt));

  // delay the event flag and the coarse stamp by the popcount latency
  reg [LAT-1:0] ev_d = 0;
  reg [31:0]    c_d [0:LAT-1];
  integer j;
  always @(posedge clk) begin
    ev_d   <= {ev_d[LAT-2:0], ev};
    c_d[0] <= coarse;
    for (j = 1; j < LAT; j = j + 1)
      c_d[j] <= c_d[j-1];
  end

  assign valid     = ev_d[LAT-1];
  assign ts_coarse = c_d[LAT-1];
  assign fine      = {{(16-W){1'b0}}, cnt};
endmodule
