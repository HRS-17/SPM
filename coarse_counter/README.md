# Coarse counter for the Red Pitaya TDC

The coarse part of the time-to-digital converter: a free-running counter on
**clk_250** that timestamps a start and a stop edge. It is meant to be combined
with the CARRY4 fine delay line in the parent folder.

```
t_hit    = coarse_count * T_clk  -  fine_code * tau      (T_clk = 4 ns)
Δt       = (C_stop - C_start) * 4 ns  -  (F_stop - F_start) * tau
```

## Why 250 MHz rather than 125 MHz

| | clk_125 | **clk_250** |
|---|---|---|
| Coarse LSB | 8 ns | **4 ns** |
| Fine chain must span (≥ 1 period + margin) | ≥ 8 ns ≈ 400–550 taps ≈ 100–140 CARRY4, about the full height of a Zynq-7010 slice column (2 clock regions × 50 rows), so it may not fit in one chain | **≥ 4 ns ≈ 200–280 taps ≈ 50–70 CARRY4, fits in one column** |
| Fine-chain nonlinearity (clock-region crossings, bin width spread) | higher | **lower** |
| Thermometer readout and encoder size | larger | **smaller** |
| Timing closure of a 32-bit counter on Zynq-7010 (-1) | trivial | easy (a 32-bit carry-chain adder fits well inside 4 ns) |
| 32-bit wrap time | 34 s | 17 s (differences are modulo 2^32, so a wrap is harmless) |
| Matches the existing fine-TDL clock | no | **yes, the fine TDL already uses clk_250** |

**Use clk_250.** The fine delay line only has to cover one coarse period, so a
faster coarse clock halves the delay line, and on the small 7010 an 8 ns chain
barely fits in a single carry column. The delay line is where most of the TDC's
error and resource cost come from. 250 MHz is still comfortable for timing on
the 7010. `clk_250_m45` is not needed for the coarse counter.

## Procedure

1. **Clock**: add `Redpitaya-125-14-clk` from
   [FPGA-Notes-for-Scientists/ip](https://github.com/dspsandbox/FPGA-Notes-for-Scientists/tree/main/ip)
   to the IP repository. Connect `adc_clk_p_i/n_i` and `adc_cdcs_o` to ports.
   Use `clk_250` and `locked`.
2. **Coarse logic** (this folder): add `coarse_tdc_top.v` with
   *Add Module* in the block design, and add the other `.v` files as sources.
   - `coarse_counter`: 32-bit free-running counter, reset while the MMCM is not locked.
   - `hit_sync`: 2-FF synchroniser and rising-edge pulse for each hit input.
   - `coarse_tdc`: arm → start → stop state machine that latches the counter.
   - `test_pulse_gen`: built-in start/stop test-pulse generator for board tests.
3. **Register bank**: add `AXI4-register-bank` with `reg_in_enabled = 4` and
   `reg_out_enabled = 2`. Connect it to the Zynq PS through an AXI interconnect
   (run *Connection Automation*).

   | Top port | Register bank | Byte offset | Meaning |
   |---|---|---|---|
   | `status`  | `regIn00`  | `0x00` | `[31]` done, `[30]` locked, `[1:0]` state |
   | `t_start` | `regIn01`  | `0x04` | coarse count at start |
   | `t_stop`  | `regIn02`  | `0x08` | coarse count at stop |
   | `delta`   | `regIn03`  | `0x0C` | `t_stop - t_start`, in 4 ns units |
   | `ctrl`    | `regOut00` | `0x40` | `[0]` arm, `[1]` soft reset, `[2]` test mode, `[3]` fire |
   | `test_delay` | `regOut01` | `0x44` | test pulse spacing, in 4 ns clock cycles |

   `status` also has `[29]` test generator busy and `[28]` test mode active.

4. **Pins**: `start_in` and `stop_in` go to extension connector E1 (DIO0_P, DIO1_P,
   LVCMOS33). See `constraints_coarse.xdc`, and check the pins against the official
   Red Pitaya XDC for your board.
5. **Constraints**: add `constraints_coarse.xdc`. If `../constraints_tdc.xdc` is
   also in the project, delete the duplicate ADC clock lines from one of them.
6. **Simulate, then build**: run `tb_coarse_tdc.v`, then synthesise, check
   `report_timing_summary` and `report_cdc`, and generate the bitstream.
7. **Test on the board**: feed start and stop from a pulse generator, or from one
   signal split with a known cable delay (about 5 ns per metre of coax), and
   compare `delta * 4 ns` with the expected delay.
8. **Next step, combining with the fine TDL**: replace `hit_sync` with the first
   sampled tap of the delay line (`taps_q[0]` rising) for each channel. The
   coarse stamp and the fine code then come from the same `clk_250` edge, and
   `Δt` follows from the formula at the top.

## Board test without a signal generator

`test_pulse_gen` makes known start/stop pairs inside the FPGA. Python sets
`test_delay = N` and writes `fire`. The generator sends a start pulse and a stop
pulse exactly N clock edges later (N × 4 ns), and the TDC must read `delta = N`.

- **Internal test mode** (`ctrl[2] = 1`): the TDC inputs are switched from the
  pins to the generator. No wires are needed. This tests the counter, the
  state machine, the register bank and the Python side.
- **External loopback** (`ctrl[2] = 0`): make `test_start_o` and `test_stop_o`
  external in the block design, uncomment their lines in `constraints_coarse.xdc`,
  and put two jumper wires on connector E1: **DIO2_P → DIO0_P** and
  **DIO3_P → DIO1_P**. This also tests the real input pins and synchronisers.

Upload `test_coarse_tdc.ipynb` with `coarse_tdc.bit` and `coarse_tdc.hwh` to the
board's Jupyter and run all cells (`notebook_test_coarse_tdc.py` is the same code
as a plain script). It prints:

```
  # | Set (cycles) | Known delay (ns) |    t_start |     t_stop |   delta | Measured (ns) | Check
  1 |            1 |              4.0 |        ... |        ... |       1 |           4.0 | PASS
  4 |          250 |           1000.0 |        ... |        ... |     250 |        1000.0 | PASS
```

Every row must be PASS. Both pulses are created on clock edges, so there is no
±1 count rounding here, unlike real external signals.

## Reading it from the PS (PYNQ example)

```python
from pynq import Overlay, MMIO
import time

ol   = Overlay("coarse_tdc.bit")
regs = ol.axi_reg_0.mmio            # or MMIO(base_address, 0x80)

STATUS, T_START, T_STOP, DELTA, CTRL = 0x00, 0x04, 0x08, 0x0C, 0x40

def measure(timeout=1.0):
    regs.write(CTRL, 0)             # disarm (clears done)
    regs.write(CTRL, 1)             # arm
    t0 = time.time()
    while not (regs.read(STATUS) >> 31) & 1:
        if time.time() - t0 > timeout:
            return None
    return regs.read(DELTA) * 4.0   # ns

print(measure(), "ns")
```

## Simulation

```bash
iverilog -g2005 -o tb.vvp tb_coarse_tdc.v coarse_tdc_top.v coarse_tdc.v coarse_counter.v hit_sync.v test_pulse_gen.v
vvp tb.vvp
```

In Vivado, set `tb_coarse_tdc` as the simulation top, set
`xsim.simulate.runtime` to `all` (the run takes about 0.45 ms of simulated
time), and run the behavioral simulation. The results appear in the Tcl Console.

The testbench drives `ctrl` from a separate 100 MHz "AXI" clock, applies
start/stop pulse pairs with different delays, and prints a table for each
measurement: input delay, `t_start`, `t_stop`, `delta`, measured time
(`delta * 4 ns`), error, and PASS/FAIL against the exact expected count.

1. **Delay sweep:** 18 delays from 1 ns to 100 µs.
2. **Same delay, different phases:** 41 ns starting at four positions within a
   clock period. It reads 10 or 11 counts, which shows the ±4 ns coarse
   quantisation.
3. **Special cases:** a stray stop before the start (ignored), and wraps of
   the 8-bit copy of the counter.
4. **40 random delays** (1 ns to 6.5 µs) at random phases. Only failures are printed.
5. **Soft reset** clears the counter.
6. **Built-in generator, internal test mode:** 0 to 25,000 cycles, must read back exactly.
7. **Built-in generator, external loopback:** pulses go out on `test_start_o` /
   `test_stop_o` and come back on `start_in` / `stop_in` through a 3.1 ns wire.

Example output:

```
  #  |  Input dt (ns) | t_start | t_stop |  delta | Measured (ns) | Error (ns) | Check
 ----+----------------+---------+--------+--------+---------------+------------+------
   7 |         33.300 |     245 |    253 |      8 |          32.0 |     -1.300 | PASS
   9 |        100.000 |     325 |    350 |     25 |         100.0 |      0.000 | PASS
  18 |     100000.000 |   17960 |  42960 |  25000 |      100000.0 |      0.000 | PASS
```

Current result: **75 measurements, 0 errors, PASS**. The measured time is
always within ±4 ns of the input delay (−2.4 to +3.0 ns in this run).

To test your own delays, edit the `delays[]` list near the end of the file
(and `N_DELAYS`), or add `measure(<delay_ns>, <phase_ns>, 0, 1);` lines.

## Limits and notes

- **Resolution is ±1 count (4 ns).** Which way it rounds depends on where the
  hits fall relative to the clock. The fine TDL removes that error.
- **Hit pulses must be wider than about 5 ns** (more than one clk_250 period) so the
  synchroniser is sure to catch them.
- **One measurement per arm.** For histograms or code-density calibration, add
  a FIFO or BRAM so many events can be stored without a PS round trip each time.
- **Clock-domain crossing.** `ctrl` is synchronised into `clk_250`. The outputs
  are read by the PS only after `done`, when they are frozen. The XDC declares
  the ADC-clock tree and `clk_fpga_0` asynchronous, which applies if the AXI bus
  runs on FCLK0.
