`timescale 1ns/1ps
module tdc_wrap #(
  parameter integer N_CARRY   = 16,      // 64 taps, chain < 2 ns
  parameter         SIM_MODEL = 0
)(
  input  wire        start_clk,          // clk_250
  input  wire        stop_clk,           // clk_250_m45
  input  wire [4:0]  ctrl,               // [0]=arm, [4:1]=word index
  output wire [31:0] status              // [31]=done, [30:0]=thermometer word
);
  localparam integer N_TAPS  = 4*N_CARRY;
  localparam integer N_WORDS = (N_TAPS + 30) / 31;
  localparam integer PAD     = N_WORDS*31 - N_TAPS;

  wire [N_TAPS-1:0] taps_q, therm;
  wire done;

  tdc_delay_line #(.N_CARRY(N_CARRY), .SIM_MODEL(SIM_MODEL))
    u_dl (.clk(stop_clk), .start(start_clk), .taps_q(taps_q));

  tdc_capture #(.N_TAPS(N_TAPS))
    u_cap (.clk(stop_clk), .arm_async(ctrl[0]), .taps_q(taps_q),
           .therm(therm), .done(done));

  wire [N_WORDS*31-1:0] padded = {{PAD{1'b0}}, therm};
  reg  [30:0] word;
  integer w;
  always @* begin
    word = 31'd0;
    for (w = 0; w < N_WORDS; w = w + 1)
      if (ctrl[4:1] == w) word = padded[w*31 +: 31];
  end

  assign status = {done, word};
endmodule