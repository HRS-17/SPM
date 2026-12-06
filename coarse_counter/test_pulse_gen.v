`timescale 1ns/1ps
// Built-in start/stop test-pulse generator, so the TDC can be tested without
// external signal generators.
//
// On each 'fire' pulse it outputs:
//   start_o : high for PW clock cycles, rising on the first edge after fire
//   stop_o  : high for PW clock cycles, rising exactly 'delay' clock edges
//             after start_o rises
//
// With clk = clk_250 the start->stop spacing is delay * 4 ns, so a TDC fed by
// these pulses must read delta = delay exactly. delay = 0 makes both pulses
// rise together (delta = 0).
//
// 'delay' comes from the AXI clock domain. It is set by the PS before 'fire'
// and is only sampled when fire arrives, so it is stable by then.
module test_pulse_gen #(
  parameter integer W  = 32,
  parameter integer PW = 4            // pulse width in clock cycles (16 ns)
)(
  input  wire         clk,
  input  wire         rst,
  input  wire         fire,           // one-cycle pulse in the clk domain
  input  wire [W-1:0] delay,          // start -> stop spacing, in clock cycles
  output reg          start_o = 1'b0,
  output reg          stop_o  = 1'b0,
  output reg          busy    = 1'b0
);
  reg [W-1:0] n = {W{1'b0}};          // latched delay
  reg [W-1:0] t = {W{1'b0}};          // cycles since start rose

  // one extra bit so n + PW cannot overflow
  wire [W:0] t_next = {1'b0, t} + 1'b1;
  wire [W:0] n_end  = {1'b0, n} + PW;

  always @(posedge clk) begin
    if (rst) begin
      busy    <= 1'b0;
      start_o <= 1'b0;
      stop_o  <= 1'b0;
    end else if (fire && !busy) begin
      busy    <= 1'b1;
      n       <= delay;
      t       <= {W{1'b0}};
      start_o <= 1'b1;
      stop_o  <= (delay == {W{1'b0}});
    end else if (busy) begin
      t       <= t_next[W-1:0];
      start_o <= (t_next < PW);
      stop_o  <= (t_next >= {1'b0, n}) && (t_next < n_end);
      if (t_next >= n_end) busy <= 1'b0;
    end
  end
endmodule
