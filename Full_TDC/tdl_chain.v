`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tdl_chain : tapped delay line (fine counter) built from CARRY4 primitives
//
//   hit --> CYINIT of CARRY4[0] --> CO[0..3] --> CI of CARRY4[1] --> ...
//   Every CO output is one "tap". On each clk edge all taps are frozen into
//   flip-flops (q1_r), giving a thermometer code: the number of 1s tells how far
//   the hit edge travelled since it entered the chain, i.e. how long before
//   the clock edge the hit arrived.
//
//   Placement: tdl_placement.xdc puts CARRY4[i] in SLICE_X?Y(Y0+i) and the four q1
//   flip-flops of that block in the same slice (AFF..DFF), so every tap has the
//   same short route into its flip-flop.
//
//   Simulation: define SIM_TDL (iverilog -DSIM_TDL, or in Vivado
//   Simulation Settings -> Verilog options -> Defines) to replace the CARRY4s
//   with a behavioural chain of TDL_TAU_NS per tap. The real CARRY4 simulation
//   model has zero delay, so without SIM_TDL every tap switches together.
// -----------------------------------------------------------------------------
`ifndef TDL_TAU_NS
  `define TDL_TAU_NS 0.017
`endif

module tdl_chain #(
  parameter integer NC = 96               // CARRY4 blocks -> 4*NC taps
)(
  input  wire            clk,
  input  wire            hit,
  output wire [4*NC-1:0] q1               // first capture stage
);
  localparam integer N = 4*NC;

  (* KEEP = "TRUE" *) wire [N-1:0] taps;

`ifdef SIM_TDL
  // ---------------- behavioural model (simulation only) ----------------
  assign #(`TDL_TAU_NS) taps[0] = hit;
  genvar k;
  generate
    for (k = 1; k < N; k = k + 1) begin : g_t
      assign #(`TDL_TAU_NS) taps[k] = taps[k-1];
    end
  endgenerate
`else
  // ---------------- real hardware: CARRY4 chain ----------------
  wire [NC:0] carry;
  assign carry[0] = 1'b0;
  genvar i;
  generate
    for (i = 0; i < NC; i = i + 1) begin : gen_c4
      (* DONT_TOUCH = "TRUE" *)
      CARRY4 u_c4 (
        .CO    (taps[4*i +: 4]),
        .O     (),
        .CI    (carry[i]),
        .CYINIT((i == 0) ? hit : 1'b0),   // the hit enters the first block only
        .DI    (4'b0000),
        .S     (4'b1111)                  // S=1 -> pure carry propagation
      );
      assign carry[i+1] = taps[4*i+3];
    end
  endgenerate
`endif

  // capture flip-flops (cell names q1_r_reg[k], used by tdl_placement.xdc)
  (* DONT_TOUCH = "TRUE" *) reg [N-1:0] q1_r = 0;
  always @(posedge clk)
    q1_r <= taps;
  assign q1 = q1_r;

endmodule
