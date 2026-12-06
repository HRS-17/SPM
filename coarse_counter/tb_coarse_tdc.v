`timescale 1ns/1ps
// Testbench for coarse_tdc_top: applies start/stop pulse pairs with different
// time delays and prints what the TDC measured in the console.
//
//   clk_250 : 250 MHz, rising edges at 2, 6, 10, ... ns  (1 count = 4 ns)
//   axi_clk : 100 MHz, unrelated phase, drives ctrl like the PS would
//
// For each delay the table shows:
//   Input dt       - delay between the start and stop pulses
//   t_start/t_stop - coarse counter values latched by the TDC
//   delta          - t_stop - t_start (counts)
//   Measured       - delta * 4 ns
//   Error          - Measured - Input dt (always within -4 .. +4 ns for a
//                    coarse-only TDC; the fine delay line removes this)
//   Check          - delta equals the number of clk_250 edges between the
//                    start and stop pulses (the exact expected value)
//
// A W=8 copy of the counter runs alongside to check wraparound.
//
// Sections [6] and [7] test the built-in test-pulse generator the same way
// the notebook does on the board: set test_delay = N cycles, fire, and the
// TDC must read delta = N (N x 4 ns).
//   [6] internal test mode (ctrl[2] = 1): no wires needed
//   [7] external loopback: generator pulses leave on test_start_o/test_stop_o
//       and come back on start_in/stop_in through a 3.1 ns "jumper wire"
// In Vivado set xsim.simulate.runtime = all (the run takes about 0.45 ms).
module tb_coarse_tdc;
  localparam real T = 4.0;                  // clk_250 period (ns)

  reg clk = 0, axi_clk = 0, locked = 0;
  reg start_in = 0, stop_in = 0;
  reg [31:0] ctrl = 0;
  reg [31:0] test_delay = 0;
  reg        loopback = 0;               // 1 = jumper DIO2->DIO0, DIO3->DIO1
  always #2   clk     = ~clk;
  always #5.3 axi_clk = ~axi_clk;

  wire [31:0] status, t_start, t_stop, delta;
  wire        test_start_o, test_stop_o;

  // external loopback: output pin -> jumper wire (3.1 ns) -> input pin
  wire lb_start, lb_stop;
  assign #3.1 lb_start = test_start_o;
  assign #3.1 lb_stop  = test_stop_o;
  wire start_pin = loopback ? lb_start : start_in;
  wire stop_pin  = loopback ? lb_stop  : stop_in;

  coarse_tdc_top dut (
    .clk(clk), .locked(locked), .start_in(start_pin), .stop_in(stop_pin),
    .ctrl(ctrl), .test_delay(test_delay),
    .status(status), .t_start(t_start), .t_stop(t_stop), .delta(delta),
    .test_start_o(test_start_o), .test_stop_o(test_stop_o)
  );

  // ---- 8-bit copy: wraps every 256 * 4 ns = 1024 ns ----
  wire       sr8, pr8, done8;
  wire [7:0] cnt8, d8, ts8, tp8;
  wire [1:0] st8;
  hit_sync       s8a (.clk(clk), .hit_async(start_in), .rise(sr8));
  hit_sync       s8b (.clk(clk), .hit_async(stop_in),  .rise(pr8));
  coarse_counter #(.W(8)) c8 (.clk(clk), .rst(~locked), .count(cnt8));
  coarse_tdc     #(.W(8)) t8 (.clk(clk), .rst(~locked), .arm(dut.arm),
                              .start_rise(sr8), .stop_rise(pr8), .count(cnt8),
                              .t_start(ts8), .t_stop(tp8), .delta(d8),
                              .done(done8), .state_o(st8));

  integer errors = 0, n_tests = 0, n_row = 0;
  real    max_err = 0.0, min_err = 0.0;

  // number of clk_250 rising edges (at 2 + 4k ns) at or before time t
  function integer edges_upto(input real t);
    edges_upto = $rtoi((t - 2.0) / T + 1000.0) - 1000;
  endfunction

  // position of time t inside a clock period, 0 .. 4 ns after an edge
  function real frac_in_period(input real t);
    frac_in_period = t - T * $rtoi(t / T);
  endfunction

  // start phase (after a clock edge) that keeps both pulses away from edges,
  // so the expected count is unambiguous
  function real pick_phase(input real dt, input real preferred);
    real ph, f;
    integer i;
    begin
      pick_phase = preferred;
      for (i = 0; i < 8; i = i + 1) begin
        ph = preferred + 0.45 * i;
        if (ph > 3.7) ph = ph - 3.4;
        f  = frac_in_period(ph + dt);
        if (f > 0.3 && f < 3.7) begin pick_phase = ph; i = 8; end
      end
    end
  endfunction

  task set_arm(input a);
    begin @(posedge axi_clk); ctrl[0] <= a; end
  endtask

  task print_header;
    begin
      $display("");
      $display("  #  |  Input dt (ns) | t_start | t_stop |  delta | Measured (ns) | Error (ns) | Check");
      $display(" ----+----------------+---------+--------+--------+---------------+------------+------");
    end
  endtask

  // One measurement: start pulse 'phase' ns after a clock edge, stop pulse
  // dt ns later. stray_stop = 1 sends an extra stop first, which must be ignored.
  task measure(input real dt, input real phase, input integer stray_stop, input integer verbose);
    real    ts, tp, meas, err;
    integer exp, w;
    reg     ok;
    begin
      set_arm(0);
      repeat (20) @(posedge clk);
      set_arm(1);
      wait (status[1:0] == 2'd1);                  // FSM in WAIT_START
      @(posedge clk); #(phase);
      if (stray_stop) begin
        stop_in = 1; #10 stop_in = 0; #26;          // 36 ns keeps the same phase
      end
      ts = $realtime;
      start_in = 1;
      fork
        begin #10 start_in = 0; end
        begin #(dt) stop_in = 1; #10 stop_in = 0; end
      join
      tp  = ts + dt;
      exp = edges_upto(tp) - edges_upto(ts);

      w = 0;
      while (!status[31] && w < 200000) begin @(posedge clk); w = w + 1; end

      meas = delta * T;
      err  = meas - dt;
      ok   = status[31] && (delta == exp) && ((t_stop - t_start) == delta) &&
             done8 && (d8 == exp[7:0]);

      n_tests = n_tests + 1;
      if (!ok) errors = errors + 1;
      if (err > max_err) max_err = err;
      if (err < min_err) min_err = err;

      if (verbose || !ok) begin
        n_row = n_row + 1;
        $display(" %3d | %14.3f | %7d | %6d | %6d | %13.1f | %10.3f | %s",
                 n_row, dt, t_start, t_stop, delta, meas, err, ok ? "PASS" : "FAIL");
        if (!ok)
          $display("      expected delta = %0d (8-bit copy: got %0d, expected %0d)",
                   exp, d8, exp[7:0]);
      end
    end
  endtask

  // ---------- built-in generator test (what the notebook does) ----------
  task print_gen_header;
    begin
      $display("");
      $display("  #  | Set delay (cycles) | Expected (ns) | t_start | t_stop |  delta | Measured (ns) | Check");
      $display(" ----+--------------------+---------------+---------+--------+--------+---------------+------");
    end
  endtask

  task gen_test(input integer n, input integer internal);
    integer w;
    reg     ok;
    begin
      @(posedge axi_clk) begin                     // disarm, fire = 0, set mode + delay
        ctrl[3:0]  <= {1'b0, internal[0] ? 1'b1 : 1'b0, 2'b00};
        test_delay <= n;
      end
      repeat (20) @(posedge clk);
      @(posedge axi_clk) ctrl[0] <= 1'b1;          // arm
      wait (status[1:0] == 2'd1);                  // FSM in WAIT_START
      repeat (3) @(posedge axi_clk);
      @(posedge axi_clk) ctrl[3] <= 1'b1;          // fire

      w = 0;
      while (!status[31] && w < n + 1000) begin @(posedge clk); w = w + 1; end

      ok = status[31] && (delta == n) && ((t_stop - t_start) == delta) &&
           (status[28] == (internal != 0));
      n_tests = n_tests + 1;
      if (!ok) errors = errors + 1;
      n_row = n_row + 1;
      $display(" %3d | %18d | %13.1f | %7d | %6d | %6d | %13.1f | %s",
               n_row, n, n * T, t_start, t_stop, delta, delta * T, ok ? "PASS" : "FAIL");
    end
  endtask

  // ---------------- test delays (ns) ----------------
  localparam integer N_DELAYS = 18;
  real delays [0:N_DELAYS-1];

  integer k, n_rand;
  real dt, ph;
  initial begin
    delays[0]  = 1.0;      delays[1]  = 3.0;      delays[2]  = 5.0;
    delays[3]  = 7.5;      delays[4]  = 10.0;     delays[5]  = 25.0;
    delays[6]  = 33.3;     delays[7]  = 50.0;     delays[8]  = 100.0;
    delays[9]  = 128.0;    delays[10] = 250.0;    delays[11] = 500.0;
    delays[12] = 1000.0;   delays[13] = 2500.0;   delays[14] = 5000.0;
    delays[15] = 10000.0;  delays[16] = 50000.0;  delays[17] = 100000.0;

    $dumpfile("tb_coarse_tdc.vcd");
    $dumpvars(0, tb_coarse_tdc);

    $display("==========================================================================================");
    $display(" Coarse TDC simulation : clk_250, 1 count = 4 ns, 32-bit counter");
    $display("==========================================================================================");

    #50 locked = 1;
    #100;
    if (status[30] !== 1'b1) begin errors = errors + 1; $display(" FAIL: locked not seen in status"); end

    // ---- 1. sweep of different delays ----
    $display("");
    $display(" [1] Delay sweep: start pulse, then stop pulse after 'Input dt'");
    print_header;
    for (k = 0; k < N_DELAYS; k = k + 1)
      measure(delays[k], pick_phase(delays[k], 1.0), 0, 1);

    // ---- 2. same delay at different start phases ----
    // Shows the +/-1 count quantisation of a coarse-only TDC.
    $display("");
    $display(" [2] Same 41 ns delay at different start phases (coarse quantisation)");
    print_header;
    measure(41.0, 0.5, 0, 1);
    measure(41.0, 1.5, 0, 1);
    measure(41.0, 2.5, 0, 1);
    measure(41.0, 3.5, 0, 1);

    // ---- 3. special cases ----
    $display("");
    $display(" [3] Special cases: stray stop before start is ignored; 8-bit counter wraps");
    print_header;
    measure(100.0,   pick_phase(100.0, 1.7), 1, 1);
    measure(1000.0,  pick_phase(1000.0, 0.9), 0, 1);
    measure(12345.6, pick_phase(12345.6, 2.2), 0, 1);

    // ---- 4. random sweep (only failures are printed) ----
    n_rand = 40;
    $display("");
    $display(" [4] %0d random delays (1 ns .. 6.5 us) at random phases, only failures printed", n_rand);
    for (k = 0; k < n_rand; k = k + 1) begin
      dt = 1.0 + ($random & 32'hFFFF) / 10.0;
      ph = pick_phase(dt, 0.3 + (($random & 32'hFF) / 255.0) * 3.4);
      measure(dt, ph, k % 5 == 0, 0);
    end

    // ---- 6. built-in generator, internal test mode ----
    $display("");
    $display(" [6] Built-in test generator, internal test mode (ctrl[2] = 1, no wires)");
    print_gen_header;
    gen_test(1,     1);
    gen_test(5,     1);
    gen_test(25,    1);
    gen_test(250,   1);
    gen_test(2500,  1);
    gen_test(25000, 1);
    gen_test(0,     1);

    // ---- 7. built-in generator, external loopback through the pins ----
    $display("");
    $display(" [7] Built-in test generator, external loopback (DIO2->DIO0, DIO3->DIO1, 3.1 ns wire)");
    loopback = 1;
    print_gen_header;
    gen_test(1,    0);
    gen_test(25,   0);
    gen_test(2500, 0);
    loopback = 0;
    @(posedge axi_clk) ctrl[3:0] <= 4'b0000;

    // ---- 5. soft reset ----
    set_arm(0);
    @(posedge axi_clk) ctrl[1] <= 1;
    repeat (10) @(posedge clk);
    if (dut.count !== 0) begin errors = errors + 1; $display(" FAIL: soft reset did not clear the counter"); end
    else $display(" [5] Soft reset clears the counter: PASS");
    @(posedge axi_clk) ctrl[1] <= 0;

    $display("");
    $display("==========================================================================================");
    $display(" %0d measurements, %0d errors -> %s", n_tests, errors, errors == 0 ? "PASS" : "FAIL");
    $display(" Measured - input error range: %0.3f .. %0.3f ns (coarse resolution 4 ns)",
             min_err, max_err);
    $display("==========================================================================================");
    $finish;
  end
endmodule
