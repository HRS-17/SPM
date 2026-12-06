`timescale 1ns/1ps
// Block-design top for the coarse counter (add with "Add Module" in Vivado IPI).
//
//   clk         <- clk_250 from the Redpitaya-125-14-clk IP
//   locked      <- locked  from the same IP
//   start_in    <- input pin (extension connector DIO0_P)
//   stop_in     <- input pin (extension connector DIO1_P)
//   ctrl        <- regOut00 of the AXI4-register-bank IP   (PS writes)
//   test_delay  <- regOut01                                 (PS writes)
//   status      -> regIn00                                  (PS reads)
//   t_start     -> regIn01
//   t_stop      -> regIn02
//   delta       -> regIn03
//   test_start_o-> optional output pin (DIO2_P) for external loopback
//   test_stop_o -> optional output pin (DIO3_P) for external loopback
//
// ctrl bits : [0] arm
//             [1] soft reset
//             [2] test mode: TDC inputs come from the built-in pulse generator
//                 instead of the start_in / stop_in pins
//             [3] fire: a 0 -> 1 change sends one start/stop test pair,
//                 test_delay clock cycles (x 4 ns) apart
// status    : [31] done, [30] locked, [29] test generator busy,
//             [28] test mode active, [1:0] FSM state
//
// The AXI register bank runs on the AXI clock, which is asynchronous to clk.
// ctrl bits are synchronised here with 2-FF chains. test_delay is written by
// the PS before fire and only sampled when fire arrives. The outputs are only
// read by the PS after it has seen done = 1, when they are frozen.
module coarse_tdc_top (
  input  wire        clk,
  input  wire        locked,
  input  wire        start_in,
  input  wire        stop_in,
  input  wire [31:0] ctrl,
  input  wire [31:0] test_delay,
  output wire [31:0] status,
  output wire [31:0] t_start,
  output wire [31:0] t_stop,
  output wire [31:0] delta,
  output wire        test_start_o,
  output wire        test_stop_o
);
  localparam integer W = 32;               // matches the 32-bit AXI registers

  // ---------- control synchronisers (AXI clock -> clk) ----------
  (* ASYNC_REG = "TRUE" *) reg [4:0] ctrl_s1 = 5'b0;
  (* ASYNC_REG = "TRUE" *) reg [4:0] ctrl_s2 = 5'b0;
  reg fire_d = 1'b0;
  always @(posedge clk) begin
    ctrl_s1 <= {locked, ctrl[3:0]};
    ctrl_s2 <= ctrl_s1;
    fire_d  <= ctrl_s2[3];
  end
  wire arm       = ctrl_s2[0];
  wire soft_rst  = ctrl_s2[1];
  wire test_mode = ctrl_s2[2];
  wire fire      = ctrl_s2[3] & ~fire_d;    // one pulse per 0 -> 1 write
  wire locked_s  = ctrl_s2[4];
  wire rst       = soft_rst | ~locked_s;

  // ---------- coarse time base ----------
  wire [W-1:0] count;
  coarse_counter #(.W(W)) u_cnt (.clk(clk), .rst(rst), .count(count));

  // ---------- built-in test pulse generator ----------
  wire tp_start, tp_stop, tp_busy;
  test_pulse_gen #(.W(W)) u_tpg (
    .clk(clk), .rst(rst), .fire(fire), .delay(test_delay),
    .start_o(tp_start), .stop_o(tp_stop), .busy(tp_busy)
  );
  assign test_start_o = tp_start;
  assign test_stop_o  = tp_stop;

  // ---------- hit inputs: pins or test generator ----------
  wire start_src = test_mode ? tp_start : start_in;
  wire stop_src  = test_mode ? tp_stop  : stop_in;

  wire start_rise, stop_rise;
  hit_sync u_sync_start (.clk(clk), .hit_async(start_src), .rise(start_rise));
  hit_sync u_sync_stop  (.clk(clk), .hit_async(stop_src),  .rise(stop_rise));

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
  assign status  = {done, locked_s, tp_busy, test_mode, 26'd0, state};
endmodule
