`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// pulse_pair : a trustable test source. One START edge and one STOP edge per
//              arm, both made from the same clock wizard (clk_wiz_2), so the
//              START/STOP skew is small and fixed.
//
//   clk_s   : START clock, clk_wiz_2/clk_out4 (25 MHz, no fine phase shift, BUFG)
//   clk_p   : STOP clock,  clk_wiz_2/clk_out5 (25 MHz, fine phase shift φ, BUFG)
//   fire    : full_tdc_top/pp_fire_o (arm level, only in pulse-pair mode)
//
//   start_o rises on a clk_s edge shortly after fire rises.
//   stop_o  rises on a clk_p edge 1 or 2 periods later (2-flip-flop handoff),
//   so STOP always comes  k*T + φ + skew  after START (k = 1 or 2, T = 40 ns)
//   and never before it. The software removes the whole k*T.
//   Both fall when fire goes low; the TDC only uses rising edges.
// -----------------------------------------------------------------------------
module pulse_pair (
  input  wire clk_s,
  input  wire clk_p,
  input  wire fire,
  output reg  start_o = 1'b0,
  output reg  stop_o  = 1'b0
);
  // fire (250 MHz domain) -> clk_s
  (* ASYNC_REG = "TRUE" *) reg [1:0] f_s = 2'b00;
  always @(posedge clk_s) begin
    f_s     <= {f_s[0], fire};
    start_o <= f_s[1];                   // START edge: always on a clk_s edge
  end

  // start_o (clk_s) -> clk_p; stop_o is the second flip-flop
  (* ASYNC_REG = "TRUE" *) reg s_p = 1'b0;
  always @(posedge clk_p) begin
    s_p    <= start_o;
    stop_o <= s_p;                       // STOP edge: always on a clk_p edge
  end
endmodule
