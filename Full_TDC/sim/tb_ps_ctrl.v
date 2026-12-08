`timescale 1ns/1ps
// tb_ps_ctrl : phase-shift controller against a simple MMCM PSDONE model
module tb_ps_ctrl;
  reg clk = 0; always #10 clk = ~clk;      // 50 MHz psclk
  reg rstn = 0, l1 = 1, l2 = 0;
  reg [31:0] target = 0;
  wire psen, psincdec; wire [31:0] pos, stat;
  reg  psdone = 0;

  ps_ctrl dut (.clk(clk), .rstn(rstn), .target(target), .psdone(psdone),
               .wiz1_locked(l1), .wiz2_locked(l2),
               .psen(psen), .psincdec(psincdec), .pos(pos), .stat(stat));

  // MMCM model: PSDONE 12 psclk cycles after PSEN, tracks the true phase
  integer phase = 0;
  always @(posedge clk) if (psen) begin
    phase = phase + (psincdec ? 1 : -1);
    repeat (12) @(posedge clk);
    psdone <= 1; @(posedge clk); psdone <= 0;
  end

  integer errs = 0;
  task go(input integer t);
    begin
      target = t;
      repeat (3) @(posedge clk);
      while (stat[2]) @(posedge clk);
      $display("target %6d -> pos %6d, MMCM phase %6d  %s", t, $signed(pos), phase,
               ($signed(pos) == t && phase == t) ? "PASS" : "FAIL");
      if (!($signed(pos) == t && phase == t)) errs = errs + 1;
    end
  endtask

  initial begin
    #100 rstn = 1; l2 = 1;
    #200;
    go(5); go(56); go(-20); go(0); go(300);
    // lock loss resets the position (MMCM returns to its static phase)
    l2 = 0; phase = 0; repeat (5) @(posedge clk); l2 = 1; target = 0;
    repeat (5) @(posedge clk);
    go(0); go(10);
    $display("%s", errs ? "FAILURES" : "ALL PASS");
    $finish;
  end
endmodule
