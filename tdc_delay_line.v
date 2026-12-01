`timescale 1ns/1ps
// Single tapped-delay-line TDC core
//   start  -> CARRY4 chain (each CO output = one tap)
//   clk    -> samples all taps into flip-flops (the "stop")
module tdc_delay_line #(
  parameter integer N_CARRY    = 40,       // 5 x 4 = 20 taps
  parameter         SIM_MODEL  = 0,       // 1 = behavioural delay model (simulation only)
  parameter real    SIM_TAP_NS = 0.020    // per-tap delay used when SIM_MODEL = 1
)(
  input  wire                 clk,
  input  wire                 start,
  (* DONT_TOUCH = "TRUE" *)
  output reg  [4*N_CARRY-1:0] taps_q
);
  localparam integer N_TAPS = 4*N_CARRY;

  (* KEEP = "TRUE" *) wire [N_TAPS-1:0] taps;
  genvar i;

  generate
    if (SIM_MODEL) begin : g_sim
      // Behavioural model: start propagates through N_TAPS delayed assigns
      assign #(SIM_TAP_NS) taps[0] = start;
      for (i = 1; i < N_TAPS; i = i + 1) begin : g_t
        assign #(SIM_TAP_NS) taps[i] = taps[i-1];
      end
    end else begin : g_hw
      // Real hardware: chain of CARRY4 primitives (S=1111, DI=0000 -> pure carry propagate)
      for (i = 0; i < N_CARRY; i = i + 1) begin : g_c
        if (i == 0) begin : first
          (* DONT_TOUCH = "TRUE" *)
          CARRY4 u (
            .CO    (taps[3:0]),
            .O     (),
            .CI    (1'b0),
            .CYINIT(start),        // fabric signal enters the chain here
            .DI    (4'b0000),
            .S     (4'b1111)
          );
        end else begin : rest
          (* DONT_TOUCH = "TRUE" *)
          CARRY4 u (
            .CO    (taps[4*i +: 4]),
            .O     (),
            .CI    (taps[4*i-1]),  // previous block's CO[3]
            .CYINIT(1'b0),
            .DI    (4'b0000),
            .S     (4'b1111)
          );
        end
      end
    end
  endgenerate

  // The "stop": clock edge freezes every tap into a flip-flop
  always @(posedge clk)
    taps_q <= taps;

endmodule