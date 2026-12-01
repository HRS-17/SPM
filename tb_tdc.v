`timescale 1ns/1ps
module tb_tdc_sim;
  localparam integer N_CARRY = 100;
  localparam integer N_TAPS  = 4*N_CARRY;   // 400
  localparam real    TAP     = 0.020;       // must match SIM_TAP_NS

  reg  start = 0, stop = 0;
  wire [N_TAPS-1:0] therm;

  tdc_sim_top #(.N_CARRY(N_CARRY)) dut (.start(start), .stop(stop), .therm(therm));

  integer ones, errors = 0;

  function integer count_ones(input [N_TAPS-1:0] v);
    integer i;
    begin
      count_ones = 0;
      for (i = 0; i < N_TAPS; i = i + 1) count_ones = count_ones + v[i];
    end
  endfunction

  task measure(input real delay_ns);
    begin
      start = 0; stop = 0; #20;            // chain needs ~8 ns to clear, so wait 20 ns
      start = 1;                           // start step
      #(delay_ns) stop = 1;                // delayed stop step
      #1;
      ones = count_ones(therm);
      $display("dt=%7.3f ns -> ones=%0d  valid=%b", delay_ns, ones,
               therm[0] & ~therm[N_TAPS-1]);
      #5;
    end
  endtask

  integer k;
  initial begin
    #10;
    // Sweep every code: dt = (k+0.5)*TAP gives exactly k ones
    for (k = 0; k <= N_TAPS; k = k + 1) begin
      measure((k + 0.5) * TAP);
      if (ones !== k) begin
        errors = errors + 1;
        $display("  FAIL: expected %0d ones", k);
      end
    end

    // Free-form tests (kept off tap boundaries)
    measure(1.005);     // 50 ones
    measure(4.005);     // 200 ones
    measure(7.995);     // 399 ones (largest valid code)
    measure(9.000);     // saturated: 400 ones

    $display(errors == 0 ? "SWEEP PASS" : "SWEEP FAIL");
    $finish;
  end
endmodule