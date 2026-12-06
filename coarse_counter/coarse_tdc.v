`timescale 1ns/1ps
// One-shot start/stop coarse time measurement.
//
//   arm 0 -> 1 : wait for the first start edge
//   start      : latch the coarse counter into t_start
//   stop       : latch the coarse counter into t_stop, set done
//   arm 1 -> 0 : clear done, ready for the next measurement
//
// Stop edges that arrive before a start are ignored. If start and stop rise
// in the same clock cycle, delta = 0.
//
// delta = t_stop - t_start (modulo 2^W), in clock periods.
module coarse_tdc #(
  parameter integer W = 32
)(
  input  wire         clk,
  input  wire         rst,
  input  wire         arm,          // already synchronised to clk
  input  wire         start_rise,   // one-cycle pulses in the clk domain
  input  wire         stop_rise,
  input  wire [W-1:0] count,        // from coarse_counter
  output reg  [W-1:0] t_start = {W{1'b0}},
  output reg  [W-1:0] t_stop  = {W{1'b0}},
  output wire [W-1:0] delta,
  output wire         done,
  output wire [1:0]   state_o
);
  localparam [1:0] S_IDLE       = 2'd0,
                   S_WAIT_START = 2'd1,
                   S_WAIT_STOP  = 2'd2,
                   S_DONE       = 2'd3;

  reg [1:0] state = S_IDLE;

  always @(posedge clk) begin
    if (rst || !arm) begin
      state <= S_IDLE;
    end else begin
      case (state)
        S_IDLE:
          state <= S_WAIT_START;

        S_WAIT_START:
          if (start_rise) begin
            t_start <= count;
            if (stop_rise) begin            // both in the same cycle
              t_stop <= count;
              state  <= S_DONE;
            end else begin
              state  <= S_WAIT_STOP;
            end
          end

        S_WAIT_STOP:
          if (stop_rise) begin
            t_stop <= count;
            state  <= S_DONE;
          end

        S_DONE: ;                           // hold until arm drops
      endcase
    end
  end

  // t_start and t_stop are frozen once done is set, so delta is stable too.
  assign delta   = t_stop - t_start;
  assign done    = (state == S_DONE);
  assign state_o = state;
endmodule
