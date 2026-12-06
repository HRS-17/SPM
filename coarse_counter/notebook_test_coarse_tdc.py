# Coarse TDC board test with the built-in test-pulse generator (no signal
# generator needed). Paste into a Jupyter notebook on the Red Pitaya (PYNQ),
# one "# %%" block per cell, or run it as a script.
#
# Needs coarse_tdc.bit and coarse_tdc.hwh (same base name) next to the notebook.

# %% Load the overlay and find the register bank
from pynq import Overlay
import time

ol = Overlay("coarse_tdc.bit")
print("IP blocks:", list(ol.ip_dict.keys()))

# Block design instance name of the AXI4 register bank ("reg_bank_0" here).
REG_BANK = "reg_bank_0"
if REG_BANK not in ol.ip_dict:
    REG_BANK = next(k for k in ol.ip_dict if "reg" in k.lower())
regs = getattr(ol, REG_BANK).mmio
print("Using register bank:", REG_BANK, hex(ol.ip_dict[REG_BANK]["phys_addr"]))

# %% Register map (see README)
STATUS, T_START, T_STOP, DELTA = 0x00, 0x04, 0x08, 0x0C   # regIn00..03
CTRL, TEST_DELAY               = 0x40, 0x44               # regOut00..01

ARM, SOFT_RST, TEST_MODE, FIRE = 1 << 0, 1 << 1, 1 << 2, 1 << 3
T_CLK_NS = 4.0                                            # clk_250 period

def status():
    s = regs.read(STATUS)
    return dict(done=(s >> 31) & 1, locked=(s >> 30) & 1,
                busy=(s >> 29) & 1, test_mode=(s >> 28) & 1, state=s & 3)

print(status())   # locked must be 1, otherwise the ADC clock is not running

# %% One measurement with the built-in generator
def wait_for(cond, timeout=0.5, what=""):
    t0 = time.time()
    while not cond():
        if time.time() - t0 > timeout:
            raise TimeoutError(f"timeout waiting for {what}: {status()}")

def gen_test(n_cycles, internal=True):
    """Send one start/stop pair n_cycles x 4 ns apart and read the TDC.

    internal=True : test mode, the generator feeds the TDC inside the FPGA.
    internal=False: external loopback, needs test_start_o/test_stop_o on
                    DIO2_P/DIO3_P and jumper wires DIO2_P->DIO0_P, DIO3_P->DIO1_P.
    """
    mode = TEST_MODE if internal else 0
    regs.write(CTRL, mode)                     # disarm, fire low
    regs.write(TEST_DELAY, n_cycles)
    regs.write(CTRL, mode | ARM)               # arm
    wait_for(lambda: status()["state"] == 1, what="WAIT_START")
    regs.write(CTRL, mode | ARM | FIRE)        # fire one start/stop pair
    wait_for(lambda: status()["done"] == 1, what="done")
    t_start, t_stop, delta = regs.read(T_START), regs.read(T_STOP), regs.read(DELTA)
    regs.write(CTRL, mode)                     # disarm, fire low again
    return t_start, t_stop, delta

# %% Run the test cases and print the table
test_cycles = [1, 5, 25, 250, 2500, 25000]     # 4 ns, 20 ns, 100 ns, 1 us, 10 us, 100 us

def run_table(internal=True):
    print("Mode:", "internal test mode" if internal else "external loopback (jumper wires)")
    print(f"{'#':>3} | {'Set (cycles)':>12} | {'Known delay (ns)':>16} | {'t_start':>10} | "
          f"{'t_stop':>10} | {'delta':>7} | {'Measured (ns)':>13} | Check")
    print("-" * 100)
    n_fail = 0
    for i, n in enumerate(test_cycles, 1):
        t_start, t_stop, delta = gen_test(n, internal)
        ok = delta == n
        n_fail += not ok
        print(f"{i:>3} | {n:>12} | {n * T_CLK_NS:>16.1f} | {t_start:>10} | "
              f"{t_stop:>10} | {delta:>7} | {delta * T_CLK_NS:>13.1f} | {'PASS' if ok else 'FAIL'}")
    print("-" * 100)
    print(f"{len(test_cycles) - n_fail}/{len(test_cycles)} passed")

run_table(internal=True)

# %% Optional: external loopback through the pins (only with the jumper wires)
# run_table(internal=False)

# %% Back to normal mode: TDC listens to the start_in / stop_in pins
regs.write(CTRL, 0)
