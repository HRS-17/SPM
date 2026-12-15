# Full TDC on Red Pitaya: coarse counter + two fine delay lines

A complete time-to-digital converter for the STEMlab 125-14 (xc7z010), built
only from standard Vivado IP (Clocking Wizard, Zynq PS, AXI) plus the
dspsandbox AXI4 register bank.

```
                         ┌──────────── full_tdc_top (250 MHz) ────────────┐
start ─► mux ─► CARRY4 ×96 (384 taps) ─► FF ─► FF ─► popcount ─► start_fine│
                                                    coarse counter ─► start_coarse
stop  ─► mux ─► CARRY4 ×96 (384 taps) ─► FF ─► FF ─► popcount ─► stop_fine │
                                                    coarse counter ─► stop_coarse
                         └─────────────────────────────────────────────────┘

dt = (stop_coarse − start_coarse) × 4 ns  −  ( t(stop_fine) − t(start_fine) )
```

`t(code)` is the time of a fine code, taken from a code-density calibration
table (the notebook builds it) or approximated as `code × τ_avg`.

## Clocks

| Wizard | Input | Output | Purpose |
|---|---|---|---|
| `clk_wiz_0` | 125 MHz ADC clock (pins U18/U19) | **250 MHz** | TDC clock: coarse counter + delay-line sampling |
| `clk_wiz_1` | FCLK_CLK0 (50 MHz) | 10 MHz | **start** test signal |
| `clk_wiz_2` | FCLK_CLK0 (50 MHz) | 10 MHz, **dynamic phase shift** | **stop** test signal, delayable in 17.857 ps steps |

Why the test wizards take FCLK and not the ADC clock: FCLK comes from the PS's
33.333 MHz crystal, so the test edges are **asynchronous** to the 250 MHz TDC
clock. They land at random positions inside the 4 ns period, which is what the
code-density calibration needs and what a real signal looks like. Start and
stop share one source, so the delay between them is fixed and known:

```
known delay = static skew (measured once) + steps × 1/(56 × f_VCO)
f_VCO = 1000 MHz  →  1 step = 17.857 ps,  56 steps = 1 ns
```

## Files

| File | What it does |
|---|---|
| `full_tdc_top.v` | Top for *Add Module*: ctrl sync, input mux, coarse counter, 2 channels, arm → start → stop state machine |
| `tdc_channel.v` | One input: delay line → 2nd FF stage → edge detect on tap 0 → popcount, with the coarse stamp pipelined alongside |
| `tdl_chain.v` | 96 × CARRY4 delay line + capture FFs (`SIM_TDL` = behavioural model for simulation) |
| `popcount.v` | Pipelined ones counter (bubble-tolerant thermometer decoder), latency 7 cycles |
| `ps_ctrl.v` | Drives `psen/psincdec` of `clk_wiz_2` until its phase equals the target from Python |
| `constraints_full_tdc.xdc` | Pins and clock groups |
| `tdl_placement.xdc` | Fixed placement: the 96 CARRY4 of each line stacked one after another in one slice column, each tap's FF in the same slice (implementation only) |
| `gen_tdl_placement.py` | Regenerates `tdl_placement.xdc` for another column, start row, `NC` or hierarchy prefix |
| `sim/tb_full_tdc.v` | 52 known-delay measurements (0 ps to 1 µs, random phases, stray stop, test mode) |
| `sim/tb_ps_ctrl.v` | Phase-shift controller against an MMCM PSDONE model |
| `test_full_tdc.ipynb` | PYNQ notebook: status, calibration, known-delay table, sweep plot, precision |
| `phase_sweep_10MHz.ipynb` | 10 MHz start vs 10 MHz stop shifted 0°–270° |
| `phase_sweep_10_25_50MHz.ipynb` | Same sweep at 10, 25 and 50 MHz (needs the clk_out2/clk_out3 outputs below) |

## Register map (AXI4 register bank, `reg_in_enabled = 8`, `reg_out_enabled = 2`)

| Offset | Register | Connected to | Meaning |
|---|---|---|---|
| `0x00` | regIn00 | `full_tdc_top/status` | `[31]` done, `[30]` TDC clock locked, `[29]` test mode, `[28]` chain saturated, `[27:16]` taps per line, `[1:0]` state |
| `0x04` | regIn01 | `start_coarse` | coarse count of the start hit |
| `0x08` | regIn02 | `start_fine` | fine code (ones count) of the start hit |
| `0x0C` | regIn03 | `stop_coarse` | coarse count of the stop hit |
| `0x10` | regIn04 | `stop_fine` | fine code of the stop hit |
| `0x14` | regIn05 | `ps_ctrl/pos` | current phase position of clk_wiz_2 (signed steps) |
| `0x18` | regIn06 | `ps_ctrl/stat` | `[0]` clk_wiz_1 locked, `[1]` clk_wiz_2 locked, `[2]` phase shift busy |
| `0x1C` | regIn07 | `hit_count` | number of start hits seen (debug) |
| `0x40` | regOut00 | `full_tdc_top/ctrl` | `[0]` arm (rising edge), `[1]` soft reset, `[2]` test mode, `[4:3]` test frequency (0 = 10, 1 = 25, 2 = 50 MHz) |
| `0x44` | regOut01 | `ps_ctrl/target` | wanted phase position (signed steps) |

## Block design, step by step

Easiest start: **File → Project → Save As** on the working coarse-counter
project (it already has the Zynq PS for the Red Pitaya, the AXI interconnect and
the register bank). Then delete the dspsandbox clock IP and the coarse-counter
module from the diagram and remove their `.v` files and the old XDC from the
project.

1. **Sources**: *Add Sources → Add or create design sources* →
   `full_tdc_top.v`, `tdc_channel.v`, `tdl_chain.v`, `popcount.v`, `ps_ctrl.v`.
   *Add or create constraints* → `constraints_full_tdc.xdc` **and**
   `tdl_placement.xdc`. Then in the Tcl console:
   ```tcl
   set_property USED_IN_SYNTHESIS false [get_files tdl_placement.xdc]
   ```
2. **Zynq PS**: FCLK_CLK0 = **50 MHz** (unchanged). M_AXI_GP0 enabled.
3. **clk_wiz_0, TDC clock** (*Add IP → Clocking Wizard*):
   - *Clocking Options*: primitive MMCM; clk_in1 = **125 MHz**, source
     **Differential clock capable pin**.
   - *Output Clocks*: clk_out1 = **250 MHz**, Drives BUFG. Under optional
     ports, **untick `reset`**, keep `locked`.
   - Click **+** on `CLK_IN1_D` to expand it. Right-click the canvas → *Create
     Port*: `adc_clk_p_i`, input, type Clock, 125 MHz. Do the same for
     `adc_clk_n_i`. Connect them to `clk_in1_p` and `clk_in1_n`.
4. **clk_wiz_1, start generator**:
   - clk_in1 = **50 MHz**, source **Global buffer** (FCLK is already on a BUFG).
   - clk_out1 = **10 MHz**, Drives **No buffer**. Untick `reset`, keep `locked`.
   - *MMCM Settings* tab: check that the VCO is **1000 MHz** (M = 20, D = 1,
     CLKOUT0_DIVIDE = 100).
5. **clk_wiz_2, stop generator**: same settings as clk_wiz_1, plus:
   - *Clocking Options*: tick **Dynamic Phase Shift**.
   - *Output Clocks*: tick **Use Fine PS** for clk_out1.
   - New pins: `psclk`, `psen`, `psincdec`, `psdone`.
6. **Add Module** (right-click canvas): `full_tdc_top` and `ps_ctrl`.
7. **Constant** (*Add IP → Constant*): width 1, value 1 → *Create Port*
   `adc_cdcs_o` (output) and connect it.
8. **Register bank**: `reg_in_enabled = 8`, `reg_out_enabled = 2`, instance
   name `reg_bank_0`.
9. **Wire it up**:

   | From | To |
   |---|---|
   | `clk_wiz_0/clk_out1` | `full_tdc_top_0/clk` |
   | `clk_wiz_0/locked` | `full_tdc_top_0/locked` |
   | `FCLK_CLK0` | `clk_wiz_1/clk_in1`, `clk_wiz_2/clk_in1`, `clk_wiz_2/psclk`, `ps_ctrl_0/clk`, AXI clocks |
   | `clk_wiz_1/clk_out1` | `full_tdc_top_0/test_start_i` |
   | `clk_wiz_2/clk_out1` | `full_tdc_top_0/test_stop_i` |
   | `clk_wiz_1/locked`, `clk_wiz_2/locked` | `ps_ctrl_0/wiz1_locked`, `ps_ctrl_0/wiz2_locked` |
   | `ps_ctrl_0/psen`, `ps_ctrl_0/psincdec` | `clk_wiz_2/psen`, `clk_wiz_2/psincdec` |
   | `clk_wiz_2/psdone` | `ps_ctrl_0/psdone` |
   | `proc_sys_reset/peripheral_aresetn` | `ps_ctrl_0/rstn` |
   | `reg_bank_0/regOut00`, `regOut01` | `full_tdc_top_0/ctrl`, `ps_ctrl_0/target` |
   | `full_tdc_top_0/status, start_coarse, start_fine, stop_coarse, stop_fine` | `regIn00 … regIn04` |
   | `ps_ctrl_0/pos`, `ps_ctrl_0/stat` | `regIn05`, `regIn06` |
   | `full_tdc_top_0/hit_count` | `regIn07` |
   | `start_in`, `stop_in` (right-click the module pins → *Make External*) | `full_tdc_top_0/start_in`, `stop_in` |

   Make sure the external port names are exactly `start_in`, `stop_in`,
   `adc_clk_p_i`, `adc_clk_n_i`, `adc_cdcs_o` (remove any `_0` suffix), because
   the XDC uses these names.
10. **Address Editor**: assign the register bank (it was already assigned in
    the coarse project).
11. **Validate** (F6) → *Create HDL Wrapper* (let Vivado manage it) →
    **Set as Top on `design_1_wrapper`**, not on `full_tdc_top`.
12. **Build**: synthesis → implementation → bitstream. Check that:
    - the implementation log has no `No cells matched` warnings for
      `tdl_placement.xdc`
    - in the implemented design (*Window → Device*) the CARRY4s of each line
      form one straight column: SLICE_X32Y2–Y97 (start), SLICE_X34Y2–Y97 (stop)
    - *Report Timing Summary* shows WNS ≥ 0
13. **Files for PYNQ**: copy and rename
    - `<proj>.runs/impl_1/design_1_wrapper.bit` → `full_tdc.bit`
    - `<proj>.gen/sources_1/bd/design_1/hw_handoff/design_1.hwh` → `full_tdc.hwh`

    Upload both, with `test_full_tdc.ipynb`, to the board's Jupyter.

If validation warns that a clock output drives the non-clock pins
`test_start_i` and `test_stop_i`, that is expected: the test clocks are used as
data inputs to the delay lines.

## Board test (notebook)

1. **Status**: all three wizards locked, start-hit counter ≈ 1 M per 0.1 s.
2. **Calibration**: 20 000 asynchronous hits → width of every fine bin. This
   also checks that the chain is longer than 4 ns (largest code < 384).
3. **Zero offset**: the start/stop skew of the two MMCMs and their routes.
4. **Known delays**: 0 to 40 ns in phase steps; each row has a known value,
   the measured mean, std and error.
5. **Sweep**: 36 ps steps over 6 ns, with a residual plot (calibrated nonlinearity).
6. **Precision**: single-shot RMS at one fixed delay.

## Simulation

```bash
iverilog -g2005 -DSIM_TDL -o tb sim/tb_full_tdc.v full_tdc_top.v tdc_channel.v tdl_chain.v popcount.v && vvp tb
iverilog -g2005 -o tbps sim/tb_ps_ctrl.v ps_ctrl.v && vvp tbps
```

In Vivado: add `SIM_TDL` under *Simulation Settings → Verilog options →
Defines*, set `xsim.simulate.runtime = all`, and use `tb_full_tdc` as the
simulation top. Expected result: `52 measurements, 0 errors -> ALL PASS` (error
within one 17 ps tap). Without `SIM_TDL`, the real CARRY4 simulation model has
no delay, so every tap switches at once.

## Things to know

- **Chain length**: 96 CARRY4 = 384 taps ≈ 5–7 ns, more than one 4 ns period,
  as long as the average tap delay is above about 10 ps. If the notebook reports
  codes at 384, increase `NC` in `full_tdc_top` (full-height columns have 150 rows) and regenerate the placement.
- **Placement**: `tdl_placement.xdc` has one `LOC` + `BEL` line for every
  CARRY4 and capture FF: CARRY4[i] in SLICE_X32Y(2+i) (start) and
  SLICE_X34Y(2+i) (stop), so the blocks follow one after another up the
  column on the dedicated CO→CI carry route. The cell names assume the
  hierarchy `design_1_i/full_tdc_top_0/inst/...`. After synthesis, check it with
  `get_cells -hier -filter {REF_NAME == CARRY4}`. If it differs, or you want
  other columns, edit `gen_tdl_placement.py` and re-run it. The chain
  crosses the clock-region boundary at Y50, which makes one wider bin there;
  the calibration handles it.
- **Test frequency**: keep the test signals at ≤ 50 MHz so their high time is
  longer than one 4 ns TDC cycle. Delays wrap at one test period (100 ns at 10 MHz).
- **External signals**: test mode off (`ctrl[2] = 0`) uses the E1 pins
  `start_in` (DIO0_P) and `stop_in` (DIO1_P). The calibration tables stay
  valid. The zero offset differs, so measure it with a known cable delay.
- **What the test checks against**: the known delay comes from the MMCM fine
  phase shift, which is very accurate. The single-shot spread also contains
  the relative jitter of the two test MMCMs, so the TDC by itself is at least as
  precise as the notebook shows.

## 25 MHz and 50 MHz test signals

`full_tdc_top` has extra inputs `test_start_25_i`, `test_stop_25_i`,
`test_start_50_i`, `test_stop_50_i`; `ctrl[4:3]` picks which pair feeds the TDC
in test mode (0 = 10 MHz, the default, so older notebooks still work).

1. **clk_wiz_1**: *Output Clocks* → enable clk_out2 = **25 MHz** and
   clk_out3 = **50 MHz**, Drives **No buffer**.
2. **clk_wiz_2**: the same, and tick **Use Fine PS** for clk_out2 and clk_out3
   too (one phase step then moves all three stop outputs).
3. *MMCM Settings* on both: VCO must stay **1000 MHz**
   (CLKFBOUT_MULT_F = 20, DIVCLK_DIVIDE = 1, dividers 100 / 40 / 20). If the
   wizard picked another value, tick *Allow Override Mode* and enter these.
4. Right-click `full_tdc_top_0` → *Refresh Module*, then connect
   `clk_wiz_1/clk_out2 → test_start_25_i`, `clk_wiz_1/clk_out3 → test_start_50_i`,
   `clk_wiz_2/clk_out2 → test_stop_25_i`, `clk_wiz_2/clk_out3 → test_stop_50_i`.
5. Validate, regenerate the bitstream, copy `.bit`/`.hwh` as before and run
   `phase_sweep_10_25_50MHz.ipynb`.

## Pulse pair: a trustable START/STOP source (`ctrl[4:3] = 3`)

With two clock wizards, the STOP clock can sit a few tens of ps *before* START at
0°, so the TDC waits a whole period and 0° reads as ≈ 40 ns. `pulse_pair.v` fixes
this: on every arm it makes **one START edge and one STOP edge**, both from
`clk_wiz_2`, with STOP launched 1–2 periods after START by a 2-flip-flop handoff.
STOP therefore always comes `k × 40 ns + φ + skew` after START (k = 1 or 2), never
before it; the notebook removes `k × 40 ns` and shows φ + skew as a signed number.

Block design:

1. **clk_wiz_2** → *Output Clocks*: add **clk_out4 = 25 MHz** (Use Fine PS **off**)
   and **clk_out5 = 25 MHz** (Use Fine PS **on**), both Drives **BUFG** (they clock
   flip-flops). *MMCM Settings*: VCO stays 1000 MHz, CLKOUT3_DIVIDE = CLKOUT4_DIVIDE = 40.
2. **Add Module** `pulse_pair`. Right-click `full_tdc_top_0` → *Refresh Module*.
3. Wire it:

   | From | To |
   |---|---|
   | `clk_wiz_2/clk_out4` | `pulse_pair_0/clk_s` |
   | `clk_wiz_2/clk_out5` | `pulse_pair_0/clk_p` |
   | `full_tdc_top_0/pp_fire_o` | `pulse_pair_0/fire` |
   | `pulse_pair_0/start_o` | `full_tdc_top_0/pp_start_i` |
   | `pulse_pair_0/stop_o` | `full_tdc_top_0/pp_stop_i` |

4. `constraints_full_tdc.xdc` already has the `set_false_path` for the
   START → STOP handoff. Validate, build, copy `.bit`/`.hwh`, and run the
   "Pulse pair" cell in `phase_sweep_10_25_50MHz.ipynb`.
