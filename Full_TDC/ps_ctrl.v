`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// ps_ctrl : drives the dynamic (fine) phase shift of clk_wiz_2, the stop
//           test-signal generator. Runs on the AXI clock (FCLK_CLK0), which
//           is also connected to clk_wiz_2/psclk.
//
//   target (regOut01, 0x44) : wanted phase position in steps (signed)
//   pos    (regIn05,  0x14) : current position in steps (signed)
//   stat   (regIn06,  0x18) : [0] clk_wiz_1 locked, [1] clk_wiz_2 locked,
//                             [2] busy (still stepping)
//
//   One step = 1/56 of the clk_wiz_2 VCO period
//   (VCO 1000 MHz -> 17.857 ps). Positive steps delay the stop signal.
//   The controller issues one PSEN pulse, waits for PSDONE, and repeats until
//   pos == target. If clk_wiz_2 loses lock the MMCM returns to its static
//   phase, so pos is cleared to 0.
// -----------------------------------------------------------------------------
module ps_ctrl (
  input  wire        clk,
  input  wire        rstn,
  input  wire [31:0] target,
  input  wire        psdone,
  input  wire        wiz1_locked,
  input  wire        wiz2_locked,
  output reg         psen     = 1'b0,
  output reg         psincdec = 1'b0,
  output reg  [31:0] pos      = 0,
  output wire [31:0] stat
);
  (* ASYNC_REG = "TRUE" *) reg [1:0] l1_s = 0, l2_s = 0;
  always @(posedge clk) begin
    l1_s <= {l1_s[0], wiz1_locked};
    l2_s <= {l2_s[0], wiz2_locked};
  end
  wire lock2 = l2_s[1];

  reg waiting = 1'b0;

  always @(posedge clk) begin
    psen <= 1'b0;
    if (!rstn || !lock2) begin
      pos     <= 0;
      waiting <= 1'b0;
    end else if (waiting) begin
      if (psdone) begin
        pos     <= psincdec ? pos + 1 : pos - 1;
        waiting <= 1'b0;
      end
    end else if (pos != target) begin
      psincdec <= ($signed(target) > $signed(pos));
      psen     <= 1'b1;
      waiting  <= 1'b1;
    end
  end

  wire busy = waiting | (pos != target);
  assign stat = {29'd0, busy, lock2, l1_s[1]};
endmodule
