`timescale 1ns/1ps
module tdc_capture #(parameter integer N_TAPS = 160)(
  input  wire              clk,
  input  wire              arm_async,        // from PS clock domain
  input  wire [N_TAPS-1:0] taps_q,
  output reg  [N_TAPS-1:0] therm = 0,
  output reg               done  = 0
);
  reg [N_TAPS-1:0] t1 = 0;
  reg [1:0]        arm_s = 0;
  always @(posedge clk) begin
    arm_s <= {arm_s[0], arm_async};            // 2-FF synchroniser
    t1    <= taps_q;                           // 2nd stage: metastability settling
    if (!arm_s[1])
      done <= 1'b0;
    else if (!done && t1[0] && !t1[N_TAPS-1]) begin   // valid edge inside the chain
      therm <= t1;
      done  <= 1'b1;
    end
  end
endmodule 