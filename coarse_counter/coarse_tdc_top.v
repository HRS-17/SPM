`timescale 1ns/1ps
// Block-design top for the coarse counter (add with "Add Module" in Vivado IPI).
//
//   clk      <- clk_250 from the Redpitaya-125-14-clk IP
//   locked   <- locked  from the same IP
//   start_in <- input pin (e.g. extension connector DIO)
//   stop_in  <- input pin
//   ctrl     <- regOut00 of the AXI4-register-bank IP   (PS writes)
//   status   -> regIn00                                  (PS reads)
//   t_start  -> regIn01
//   t_stop   -> regIn02
//   delta    -> regIn03
//
// ctrl bits : [0] arm, [1] soft reset
// status    : [31] done, [30] locked, [1:0] FSM state
//
// The AXI register bank runs on the AXI clock, which is asynchronous to clk.
// ctrl bits are synchronised here with 2-FF chains. The outputs are only read
// by the PS after it has seen done = 1, and t_start/t_stop/delta are frozen by
// then, so they need no synchroniser.
module coarse_tdc_top (
  input  wire        clk,
  input  wire        locked,
  input  wire        start_in,
  input  wire        stop_in,
  input  wire [31:0] ctrl,
  output wire [31:0] status,
  output wire [31:0] t_start,
  output wire [31:0] t_stop,
  output wire [31:0] delta
);
  localparam integer W = 32;               // matches the 32-bit AXI registers

  // ---------- control synchronisers (AXI clock -> clk) ----------
  (* ASYNC_REG = "TRUE" *) reg [2:0] ctrl_s1 = 3'b0;
  (* ASYNC_REG = "TRUE" *) reg [2:0] ctrl_s2 = 3'b0;
  always @(posedge clk) begin
    ctrl_s1 <= {locked, ctrl[1], ctrl[0]};
    ctrl_s2 <= ctrl_s1;
  end
  wire arm       = ctrl_s2[0];
  wire soft_rst  = ctrl_s2[1];
  wire locked_s  = ctrl_s2[2];
  wire rst       = soft_rst | ~locked_s;

  // ---------- coarse time base ----------
  wire [W-1:0] count;
  coarse_counter #(.W(W)) u_cnt (.clk(clk), .rst(rst), .count(count));

  // ---------- hit inputs ----------
  wire start_rise, stop_rise;
  hit_sync u_sync_start (.clk(clk), .hit_async(start_in), .rise(start_rise));
  hit_sync u_sync_stop  (.clk(clk), .hit_async(stop_in),  .rise(stop_rise));

  // ---------- measurement ----------
  wire [W-1:0] ts, tp, dl;
  wire         done;
  wire [1:0]   state;
  coarse_tdc #(.W(W)) u_tdc (
    .clk(clk), .rst(rst), .arm(arm),
    .start_rise(start_rise), .stop_rise(stop_rise), .count(count),
    .t_start(ts), .t_stop(tp), .delta(dl), .done(done), .state_o(state)
  );

  assign t_start = ts;
  assign t_stop  = tp;
  assign delta   = dl;
  assign status  = {done, locked_s, 28'd0, state};
endmodule
