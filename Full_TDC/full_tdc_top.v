`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// full_tdc_top : coarse counter + two fine delay lines (start, stop)
//                Add this module to the block design with "Add Module".
//
//   clk          : 250 MHz from clk_wiz_0 (TDC clock, 4 ns coarse LSB)
//   locked       : clk_wiz_0 locked
//   start_in/stop_in         : external pins (E1 DIO0_P / DIO1_P)
//   test_start_i/test_stop_i       : 10 MHz test signals (clk_wiz_1/2 clk_out1)
//   test_start_25_i/test_stop_25_i : 25 MHz test signals (clk_wiz_1/2 clk_out2)
//   test_start_50_i/test_stop_50_i : 50 MHz test signals (clk_wiz_1/2 clk_out3)
//   pp_start_i/pp_stop_i           : pulse pair from pulse_pair.v (one START, one STOP per arm)
//   pp_fire_o                      : arm level to pulse_pair/fire (high only in pulse-pair mode)
//
//   ctrl (regOut00, 0x40):
//     [0] arm        rising edge starts one measurement
//     [1] soft reset
//     [2] test mode  1 = TDC inputs come from clk_wiz_1/2, 0 = from the pins
//     [4:3] test source  0 = 10 MHz, 1 = 25 MHz, 2 = 50 MHz, 3 = pulse pair
//
//   Results (regIn01..04) are held until the next arm, so the PS can read them
//   at any time after done=1 even though they belong to the 250 MHz domain.
//
//   Delay:   dt = (stop_coarse - start_coarse) * 4 ns - (t(stop_fine) - t(start_fine))
// -----------------------------------------------------------------------------
module full_tdc_top #(
  parameter integer NC = 96                 // CARRY4 blocks per delay line
)(
  input  wire        clk,
  input  wire        locked,
  input  wire        start_in,
  input  wire        stop_in,
  input  wire        test_start_i,
  input  wire        test_stop_i,
  input  wire        test_start_25_i,
  input  wire        test_stop_25_i,
  input  wire        test_start_50_i,
  input  wire        test_stop_50_i,
  input  wire        pp_start_i,
  input  wire        pp_stop_i,
  output wire        pp_fire_o,
  input  wire [31:0] ctrl,
  output wire [31:0] status,
  output reg  [31:0] start_coarse = 0,
  output reg  [31:0] start_fine   = 0,
  output reg  [31:0] stop_coarse  = 0,
  output reg  [31:0] stop_fine    = 0,
  output reg  [31:0] hit_count    = 0
);
  localparam integer N = 4*NC;

  // ---------------- control from the AXI domain (2-FF sync) ----------------
  (* ASYNC_REG = "TRUE" *) reg [5:0] ctrl_s1 = 0, ctrl_s2 = 0;
  always @(posedge clk) begin
    ctrl_s1 <= {locked, ctrl[4:0]};
    ctrl_s2 <= ctrl_s1;
  end
  wire       locked_s  = ctrl_s2[5];
  wire [1:0] fsel      = ctrl_s2[4:3];
  wire       test_mode = ctrl_s2[2];
  wire rst       = ~locked_s | ctrl_s2[1];
  reg  arm_q = 1'b0;
  always @(posedge clk) arm_q <= ctrl_s2[0];
  wire arm_rise = ctrl_s2[0] & ~arm_q;

  // ---------------- input select ----------------
  // fsel is static while measuring, so this is a fixed LUT path into each chain
  wire test_start = (fsel == 2'd3) ? pp_start_i      :
                    (fsel == 2'd2) ? test_start_50_i :
                    (fsel == 2'd1) ? test_start_25_i : test_start_i;
  wire test_stop  = (fsel == 2'd3) ? pp_stop_i       :
                    (fsel == 2'd2) ? test_stop_50_i  :
                    (fsel == 2'd1) ? test_stop_25_i  : test_stop_i;
  // pulse pair: one START/STOP pair each time arm goes high (fires after the FSM is armed)
  assign pp_fire_o = ctrl_s2[0] & test_mode & (fsel == 2'd3);
  wire start_hit = test_mode ? test_start : start_in;
  wire stop_hit  = test_mode ? test_stop  : stop_in;

  // ---------------- coarse counter ----------------
  reg [31:0] coarse = 0;
  always @(posedge clk)
    if (rst) coarse <= 0;
    else     coarse <= coarse + 1'b1;

  // ---------------- two channels ----------------
  wire        sv, pv;
  wire [31:0] sc, pc;
  wire [15:0] sf, pf;

  tdc_channel #(.NC(NC)) u_ch_start (
    .clk(clk), .hit(start_hit), .coarse(coarse),
    .valid(sv), .ts_coarse(sc), .fine(sf));

  tdc_channel #(.NC(NC)) u_ch_stop (
    .clk(clk), .hit(stop_hit), .coarse(coarse),
    .valid(pv), .ts_coarse(pc), .fine(pf));

  // ---------------- measurement state machine ----------------
  localparam [1:0] IDLE = 2'd0, WAIT_START = 2'd1, WAIT_STOP = 2'd2, DONE = 2'd3;
  reg [1:0] state = IDLE;
  reg       sat   = 1'b0;      // a captured fine code hit the end of the chain

  always @(posedge clk) begin
    if (rst) begin
      state     <= IDLE;
      sat       <= 1'b0;
      hit_count <= 0;
    end else begin
      if (sv) hit_count <= hit_count + 1'b1;

      case (state)
        IDLE, DONE:
          if (arm_rise) begin
            state <= WAIT_START;
            sat   <= 1'b0;
          end

        WAIT_START:
          if (sv) begin
            start_coarse <= sc;
            start_fine   <= sf;
            if (sf >= N) sat <= 1'b1;
            // stop in the same clock cycle but not earlier than start
            // (later hit -> fewer taps travelled -> smaller fine code)
            if (pv && (pf <= sf)) begin
              stop_coarse <= pc;
              stop_fine   <= pf;
              if (pf >= N) sat <= 1'b1;
              state       <= DONE;
            end else
              state <= WAIT_STOP;
          end
          // a stop without a start is ignored

        WAIT_STOP:
          if (pv) begin
            stop_coarse <= pc;
            stop_fine   <= pf;
            if (pf >= N) sat <= 1'b1;
            state       <= DONE;
          end
      endcase
    end
  end

  wire [11:0] ntaps = N;
  assign status = {(state == DONE), locked_s, test_mode, sat,
                   ntaps, 12'd0, fsel, state};
endmodule
