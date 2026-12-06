`timescale 1ns/1ps
// Testbench for coarse_tdc_top (32-bit) plus a W=8 copy to check counter wrap.
//
//   clk_250 : posedges at 2, 6, 10, ... ns
//   axi_clk : 100 MHz, unrelated phase, drives ctrl like the PS would
//
// Expected coarse delta = number of clk_250 rising edges in (t_start, t_stop]
//                       = floor((t_stop-2)/4) - floor((t_start-2)/4)
// Hits are kept away from clock edges so the expected value is unambiguous.
module tb_coarse_tdc;
  localparam real T = 4.0;

  reg clk = 0, axi_clk = 0, locked = 0;
  reg start_in = 0, stop_in = 0;
  reg [31:0] ctrl = 0;
  always #2   clk     = ~clk;
  always #5.3 axi_clk = ~axi_clk;

  wire [31:0] status, t_start, t_stop, delta;
  coarse_tdc_top dut (
    .clk(clk), .locked(locked), .start_in(start_in), .stop_in(stop_in),
    .ctrl(ctrl), .status(status), .t_start(t_start), .t_stop(t_stop), .delta(delta)
  );

  // ---- 8-bit copy: wraps every 256 * 4 ns = 1024 ns ----
  wire       sr8, pr8;
  wire [7:0] cnt8, d8, ts8, tp8;
  wire       done8;
  wire [1:0] st8;
  hit_sync       s8a (.clk(clk), .hit_async(start_in), .rise(sr8));
  hit_sync       s8b (.clk(clk), .hit_async(stop_in),  .rise(pr8));
  coarse_counter #(.W(8)) c8 (.clk(clk), .rst(~locked), .count(cnt8));
  coarse_tdc     #(.W(8)) t8 (.clk(clk), .rst(~locked), .arm(dut.arm),
                              .start_rise(sr8), .stop_rise(pr8), .count(cnt8),
                              .t_start(ts8), .t_stop(tp8), .delta(d8),
                              .done(done8), .state_o(st8));

  integer errors = 0, n_tests = 0;

  function integer edges_upto(input real t);   // rising edges at 2+4k <= t
    edges_upto = $rtoi((t - 2.0) / T + 1000.0) - 1000;
  endfunction

  task set_arm(input a);
    begin @(posedge axi_clk); ctrl[0] <= a; end
  endtask

  // one measurement: start at absolute time ts, stop dt ns later
  task measure(input real dt, input real phase, input integer extra_stop_before);
    real ts, tp;
    integer exp, w;
    begin
      set_arm(0);
      repeat (20) @(posedge clk);
      set_arm(1);
      wait (status[1:0] == 2'd1);                  // FSM in WAIT_START
      // align to a clock edge, then offset by 'phase' (0.3 .. 3.7 ns)
      @(posedge clk); #(phase);
      if (extra_stop_before) begin                // stray stop must be ignored
        stop_in = 1; #10 stop_in = 0; #26;   // 36 ns keeps the same phase
      end
      ts = $realtime;
      start_in = 1;
      fork
        begin #10 start_in = 0; end
        begin #(dt) stop_in = 1; #10 stop_in = 0; end
      join
      tp = ts + dt;
      exp = edges_upto(tp) - edges_upto(ts);

      w = 0;
      while (!status[31] && w < 100000) begin @(posedge clk); w = w + 1; end

      n_tests = n_tests + 1;
      if (!status[31] || delta !== exp || (t_stop - t_start) !== delta ||
          !done8 || d8 !== exp[7:0]) begin
        errors = errors + 1;
        $display("FAIL dt=%0.3f ph=%0.2f : done=%b delta=%0d exp=%0d | d8=%0d exp8=%0d",
                 dt, phase, status[31], delta, exp, d8, exp[7:0]);
      end else
        $display("ok   dt=%9.3f ns  delta=%0d cycles (%0.0f ns)  t_start=%0d  8-bit: %0d->%0d d8=%0d",
                 dt, delta, delta*T, t_start, ts8, tp8, d8);
    end
  endtask

  integer k;
  real dt, ph;
  initial begin
    $dumpfile("tb_coarse_tdc.vcd");
    $dumpvars(0, tb_coarse_tdc);

    #50 locked = 1;
    #100;
    if (status[30] !== 1'b1) begin errors = errors + 1; $display("FAIL locked not seen"); end

    // directed cases
    measure(1.0,    0.5, 0);   // start & stop in the same period -> 0
    measure(2.0,    2.5, 0);   // crosses one edge -> 1
    measure(40.0,   1.0, 0);   // exactly 10 periods
    measure(41.0,   2.5, 0);   // start 2.5 ns, stop 43.5 ns past an edge -> 10
    measure(100.0,  1.7, 1);   // stray stop before start is ignored
    measure(1000.0, 0.9, 0);   // 1 us: 8-bit copy wraps
    measure(12345.6,2.2, 0);   // long interval, many 8-bit wraps

    // random sweep
    for (k = 0; k < 40; k = k + 1) begin
      dt = 1.0 + ($random & 32'hFFFF) / 10.0;          // 1 ns .. ~6.5 us
      ph = 0.3 + (($random & 32'hFF) / 255.0) * 3.4;   // stay off clock edges
      // keep the stop off clock edges too
      if ((ph + dt) - 4.0*$rtoi((ph + dt)/4.0) < 0.3) dt = dt + 0.5;
      if ((ph + dt) - 4.0*$rtoi((ph + dt)/4.0) > 3.7) dt = dt - 0.5;
      measure(dt, ph, k % 5 == 0);
    end

    // soft reset clears the counter
    set_arm(0);
    @(posedge axi_clk) ctrl[1] <= 1;
    repeat (10) @(posedge clk);
    if (dut.count !== 0) begin errors = errors + 1; $display("FAIL soft reset"); end
    @(posedge axi_clk) ctrl[1] <= 0;

    $display("%0d measurements, %0d errors -> %s", n_tests, errors,
             errors == 0 ? "PASS" : "FAIL");
    $finish;
  end
endmodule
