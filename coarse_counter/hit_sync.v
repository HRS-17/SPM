`timescale 1ns/1ps
// Brings an asynchronous hit (start / stop pulse from a pin) into the counter
// clock domain and outputs a one-cycle pulse on its rising edge.
//
// Latency is a fixed 2-3 clock cycles. Start and stop go through identical
// synchronisers, so the latency cancels in (t_stop - t_start).
//
// When this is combined with the fine TDL, replace this block with the first
// sampled tap of the delay line (taps_q[0]): it is already in the clk domain,
// and then the coarse stamp and the fine code come from the same clock edge.
module hit_sync (
  input  wire clk,
  input  wire hit_async,
  output wire rise
);
  (* ASYNC_REG = "TRUE" *) reg s1 = 1'b0;
  (* ASYNC_REG = "TRUE" *) reg s2 = 1'b0;
  reg s3 = 1'b0;

  always @(posedge clk) begin
    s1 <= hit_async;
    s2 <= s1;
    s3 <= s2;
  end

  assign rise = s2 & ~s3;
endmodule
