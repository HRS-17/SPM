`timescale 1ns/1ps
module tdc_sim_top #(
  parameter integer N_CARRY = 100         // 100 x 4 = 400 taps = 8 ns at 20 ps/tap
)(
  input  wire                 start,
  input  wire                 stop,
  output wire [4*N_CARRY-1:0] therm
);
  tdc_delay_line #(.N_CARRY(N_CARRY), .SIM_MODEL(1), .SIM_TAP_NS(0.020))
    u_dl (.clk(stop), .start(start), .taps_q(therm));
endmodule