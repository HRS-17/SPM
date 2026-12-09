`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_full_tdc : full TDC (coarse + 2 fine delay lines) with known delays
//
//   iverilog:  iverilog -g2005 -DSIM_TDL -o tb sim/tb_full_tdc.v full_tdc_top.v \
//                  tdc_channel.v tdl_chain.v popcount.v && vvp tb
//   Vivado  :  add SIM_TDL under Simulation Settings -> Verilog options ->
//              Defines, set xsim.simulate.runtime = all, run.
//
//   The behavioural delay line has 17 ps per tap, so
//   dt = (C_stop - C_start) * 4 ns - (F_stop - F_start) * 0.017 ns
//   and every row must be within one tap (17 ps) of the known delay.
// -----------------------------------------------------------------------------
module tb_full_tdc;
  localparam real TCLK = 4.0;
  localparam real TAU  = 0.017;
  localparam real TOL  = 0.0175;

  reg clk = 0;
  always #(TCLK/2) clk = ~clk;

  reg        locked = 0;
  reg        start_in = 0, stop_in = 0;
  reg        test_start = 0, test_stop = 0;
  reg        t50_start = 0, t50_stop = 0;
  reg [31:0] ctrl = 0;
  wire [31:0] status, sc, sf, pc, pf, hits;

  full_tdc_top #(.NC(96)) dut (
    .clk(clk), .locked(locked),
    .start_in(start_in), .stop_in(stop_in),
    .test_start_i(test_start), .test_stop_i(test_stop),
    .test_start_25_i(1'b0), .test_stop_25_i(1'b0),
    .test_start_50_i(t50_start), .test_stop_50_i(t50_stop),
    .ctrl(ctrl), .status(status),
    .start_coarse(sc), .start_fine(sf), .stop_coarse(pc), .stop_fine(pf),
    .hit_count(hits));

  integer n_meas = 0, n_err = 0, seed = 7;
  real dt;

  task arm(input [31:0] mode_bits);
    begin
      ctrl = mode_bits;            // arm low
      repeat (4) @(posedge clk);
      ctrl = mode_bits | 32'd1;    // arm rising edge
      repeat (4) @(posedge clk);
    end
  endtask

  task wait_done(output ok);
    integer t;
    begin
      ok = 0;
      for (t = 0; t < 2000 && !ok; t = t + 1) begin
        @(posedge clk);
        if (status[31]) ok = 1;
      end
    end
  endtask

  task report(input real known, input [8*12-1:0] tag);
    real err;
    begin
      dt  = ($signed(pc - sc)) * TCLK - ($signed(pf - sf)) * TAU;
      err = dt - known;
      n_meas = n_meas + 1;
      if (err > TOL || err < -TOL || status[28]) n_err = n_err + 1;
      // plain format flags only: xsim does not support %-10s or %+7.3f
      if (err > TOL || err < -TOL || status[28])
        $display("%3d | %10s | %10.3f | %6d %4d | %6d %4d | %10.3f | %7.3f | FAIL",
                 n_meas, tag, known, sc, sf, pc, pf, dt, err);
      else
        $display("%3d | %10s | %10.3f | %6d %4d | %6d %4d | %10.3f | %7.3f | PASS",
                 n_meas, tag, known, sc, sf, pc, pf, dt, err);
    end
  endtask

  // one start pulse at a random phase, one stop pulse 'delay' ns later
  task meas_ext(input real delay, input [8*12-1:0] tag);
    real ph;
    reg ok;
    begin
      arm(32'd0);
      @(posedge clk);
      ph = ($unsigned($random(seed)) % 4000) / 1000.0;   // 0..3.999 ns
      #(ph);
      fork
        begin start_in = 1; #20 start_in = 0; end
        begin #(delay) stop_in = 1; #20 stop_in = 0; end
      join
      wait_done(ok);
      if (!ok) begin
        n_meas = n_meas + 1; n_err = n_err + 1;
        $display("%3d | %10s | %10.3f | TIMEOUT", n_meas, tag, delay);
      end else
        report(delay, tag);
      #50;
    end
  endtask

  integer i;
  real d;
  reg ok;
  initial begin
`ifndef SIM_TDL
    $display("\n*** ERROR: SIM_TDL is not defined. The CARRY4 model has no delay, so every");
    $display("*** fine code reads 384. Vivado: set_property verilog_define {SIM_TDL} [get_filesets sim_1]");
    $display("*** then close and relaunch the simulation.\n");
    $finish;
`endif
    $display("\n=== Full TDC (coarse 4 ns + 2 x 384-tap fine line, tau = 17 ps) ===");
    $display("  # |       case |  known(ns) |  Cst  Fst |  Csp  Fsp |  meas(ns) | err(ns) |");
    $display("----+------------+------------+-----------+-----------+------------+---------+-----");
    #100 locked = 1;
    #100;

    // [1] fixed delays, sub-tap to microseconds
    meas_ext(0.000,  "same time");
    meas_ext(0.010,  "fixed");
    meas_ext(0.050,  "fixed");
    meas_ext(0.300,  "fixed");
    meas_ext(1.234,  "fixed");
    meas_ext(2.000,  "fixed");
    meas_ext(3.990,  "fixed");
    meas_ext(4.000,  "fixed");
    meas_ext(4.010,  "fixed");
    meas_ext(5.555,  "fixed");
    meas_ext(7.777,  "fixed");
    meas_ext(12.345, "fixed");
    meas_ext(25.000, "fixed");
    meas_ext(50.505, "fixed");
    meas_ext(99.900, "fixed");
    meas_ext(333.333,"fixed");
    meas_ext(1000.01,"fixed");

    // [2] the same delay at many random phases of the 250 MHz clock
    for (i = 0; i < 8; i = i + 1) meas_ext(6.789, "phase scan");

    // [3] random delays 0..50 ns
    for (i = 0; i < 20; i = i + 1) begin
      d = ($unsigned($random(seed)) % 50000) / 1000.0;
      meas_ext(d, "random");
    end

    // [4] stray stop before the start is ignored
    arm(32'd0);
    @(posedge clk); #1.3;
    stop_in = 1; #10 stop_in = 0;          // ignored
    #5  start_in = 1;                      // start
    #7.25 stop_in = 1;                     // real stop, 7.25 ns after start
    #20 start_in = 0; stop_in = 0;
    wait_done(ok);
    report(7.25, "stray stop");
    #50;

    // [5] test mode: 10 MHz clocks, stop lags start by 12.345 ns
    fork
      begin : gen_start forever begin #50 test_start = ~test_start; end end
      begin : gen_stop  #12.345 forever begin #50 test_stop = ~test_stop; end end
      begin
        for (i = 0; i < 6; i = i + 1) begin
          arm(32'd4);
          wait_done(ok);
          report(12.345, "test mode");
        end
        disable gen_start; disable gen_stop;
      end
    join

    // [6] test mode, 50 MHz input selected (ctrl[4:3] = 2): stop lags by 3.21 ns
    fork
      begin : g50a forever begin #10 t50_start = ~t50_start; end end
      begin : g50b #3.21 forever begin #10 t50_stop = ~t50_stop; end end
      begin
        for (i = 0; i < 4; i = i + 1) begin
          arm(32'd4 | (32'd2 << 3));
          wait_done(ok);
          report(3.21, "test 50MHz");
        end
        disable g50a; disable g50b;
      end
    join

    $display("\n%0d measurements, %0d errors -> %s\n", n_meas, n_err,
             (n_err == 0) ? "ALL PASS" : "FAILURES");
    $finish;
  end
endmodule
