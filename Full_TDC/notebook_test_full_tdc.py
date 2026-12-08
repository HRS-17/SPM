# %% [markdown]
# # Full TDC test on Red Pitaya (coarse 4 ns + two CARRY4 fine delay lines)
#
# The start and stop test signals come from **clk_wiz_1** and **clk_wiz_2**
# (same frequency, both fed by FCLK_CLK0). clk_wiz_2 has dynamic phase shift,
# so the stop signal can be delayed in exact steps of 1/56 of its VCO period
# (17.857 ps at VCO = 1000 MHz). That gives known delays to check the TDC against.
#
# Upload `full_tdc.bit` and `full_tdc.hwh` (same base name) next to this notebook.
#
# Steps: 1 load → 2 status → 3 calibration (code density) → 4 zero offset →
# 5 table of known delays → 6 fine sweep plot → 7 precision → 8 reset

# %%
from pynq import Overlay, MMIO
import numpy as np
import time
import matplotlib.pyplot as plt

ol = Overlay("full_tdc.bit")
print("IP blocks:", list(ol.ip_dict.keys()))

# Block design instance name of the AXI4 register bank
REG_BANK = "reg_bank_0"
if REG_BANK not in ol.ip_dict:
    REG_BANK = next(k for k in ol.ip_dict if "reg" in k.lower())
regs = MMIO(ol.ip_dict[REG_BANK]["phys_addr"], 0x80)
print("Using register bank:", REG_BANK, hex(ol.ip_dict[REG_BANK]["phys_addr"]))

# %%
# ---------------- register map ----------------
STATUS, ST_C, ST_F, SP_C, SP_F, PS_POS, PS_STAT, HITS = 0x00, 0x04, 0x08, 0x0C, 0x10, 0x14, 0x18, 0x1C
CTRL, PS_TARGET = 0x40, 0x44
ARM, SOFT_RST, TEST_MODE = 1, 2, 4

# ---------------- constants: match these to your clocking wizards ----------------
T_CLK   = 4000.0          # ps, TDC clock period (clk_wiz_0 = 250 MHz)
F_TEST  = 10e6            # Hz, clk_wiz_1 / clk_wiz_2 output frequency
F_VCO   = 1000e6          # Hz, clk_wiz_2 VCO (Clocking Wizard "MMCM Settings" / summary)
T_TEST  = 1e12 / F_TEST   # ps, test-signal period (largest delay before it wraps)
STEP_PS = 1e12 / (56 * F_VCO)
SIGN    = +1              # shift direction; measured automatically in section 4
print(f"Phase step = {STEP_PS:.3f} ps, test period = {T_TEST/1000:.1f} ns")

def s32(x):
    return x - (1 << 32) if x & 0x80000000 else x

def status():
    s = regs.read(STATUS)
    p = regs.read(PS_STAT)
    return dict(done=(s >> 31) & 1, locked_tdc=(s >> 30) & 1, test_mode=(s >> 29) & 1,
                saturated=(s >> 28) & 1, ntaps=(s >> 16) & 0xFFF, state=s & 3,
                wiz1_locked=p & 1, wiz2_locked=(p >> 1) & 1, ps_busy=(p >> 2) & 1,
                ps_pos=s32(regs.read(PS_POS)), hits=regs.read(HITS))

def set_phase(steps, timeout=2.0):
    """Move the stop signal to an absolute phase position (in steps)."""
    regs.write(PS_TARGET, int(steps) & 0xFFFFFFFF)
    t0 = time.time()
    while (regs.read(PS_STAT) >> 2) & 1:
        if time.time() - t0 > timeout:
            raise RuntimeError("phase shift did not finish (is clk_wiz_2 locked?)")
    return s32(regs.read(PS_POS))

def measure_raw(test=True, timeout=0.05):
    """One measurement -> (start_coarse, start_fine, stop_coarse, stop_fine) or None."""
    mode = TEST_MODE if test else 0
    regs.write(CTRL, mode)
    regs.write(CTRL, mode | ARM)
    t0 = time.time()
    while not (regs.read(STATUS) >> 31) & 1:
        if time.time() - t0 > timeout:
            return None
    return (regs.read(ST_C), regs.read(ST_F), regs.read(SP_C), regs.read(SP_F))

def collect(n, test=True):
    out = []
    while len(out) < n:
        r = measure_raw(test)
        if r is not None:
            out.append(r)
    return np.array(out, dtype=np.int64)

# %% [markdown]
# ## 2. Status
# All three clocking wizards must be locked, and the start-hit counter must
# increase in test mode (a 10 MHz start signal gives 10 million hits per second).

# %%
regs.write(CTRL, SOFT_RST | TEST_MODE); regs.write(CTRL, TEST_MODE)
set_phase(0)
st = status()
for k, v in st.items():
    print(f"{k:12s} {v}")
h0 = regs.read(HITS); time.sleep(0.1); h1 = regs.read(HITS)
print(f"start hits in 0.1 s: {(h1 - h0) & 0xFFFFFFFF}  (expected about {F_TEST*0.1:.0f})")
NTAPS = st["ntaps"]
assert st["locked_tdc"] and st["wiz1_locked"] and st["wiz2_locked"], "a clocking wizard is not locked"

for i in range(5):
    print("raw (start_coarse, start_fine, stop_coarse, stop_fine):", measure_raw())

# %% [markdown]
# ## 3. Calibration: code-density test
# The test signals come from FCLK (33.333 MHz PS crystal), the TDC clock from the
# 125 MHz ADC crystal, so hits land at random phases of the 4 ns clock. Each fine
# code then appears in proportion to its bin width:
#
# `width[k] = T_CLK * hits_in_code[k] / total_hits`,
# and the time of code k is the cumulative width up to the middle of bin k.

# %%
N_CAL = 20000
BASE_STEPS = 280                       # about 5 ns: keeps stop clearly after start
set_phase(BASE_STEPS)
t0 = time.time()
cal = collect(N_CAL)
print(f"{N_CAL} measurements in {time.time()-t0:.1f} s")

def build_lut(codes):
    # Zynq is a 32-bit ARM: bincount needs native ints (intp), not int64
    h = np.bincount(np.asarray(codes).astype(np.intp), minlength=NTAPS + 1).astype(float)
    width = T_CLK * h / h.sum()
    lut = np.cumsum(width) - width / 2         # time of each code (bin centre), ps
    return lut, width, h

lut_start, w_start, h_start = build_lut(cal[:, 1])
lut_stop,  w_stop,  h_stop  = build_lut(cal[:, 3])

for name, w, h in (("start", w_start, h_start), ("stop", w_stop, h_stop)):
    used = np.nonzero(h)[0]
    print(f"{name}: codes {used.min()}..{used.max()} ({len(used)} bins in 4 ns), "
          f"mean bin {T_CLK/len(used):.1f} ps, widest {w.max():.1f} ps")
    if len(used) < 20:
        print("  WARNING: very few codes used. The test signals look synchronous to the "
              "TDC clock; feed clk_wiz_1/2 from FCLK_CLK0, not from the ADC clock.")
    if used.max() >= NTAPS:
        print("  WARNING: codes reach the end of the chain; the line is shorter than 4 ns")

fig, ax = plt.subplots(1, 2, figsize=(12, 3.5))
ax[0].bar(np.arange(len(w_start)), w_start, width=1.0, label="start")
ax[0].bar(np.arange(len(w_stop)),  w_stop,  width=1.0, alpha=0.6, label="stop")
ax[0].set_xlabel("fine code (ones count)"); ax[0].set_ylabel("bin width (ps)"); ax[0].legend()
ax[0].set_xlim(0, max(np.nonzero(h_start)[0].max(), np.nonzero(h_stop)[0].max()) + 5)
ax[1].plot(lut_start, label="start"); ax[1].plot(lut_stop, label="stop")
ax[1].set_xlabel("fine code"); ax[1].set_ylabel("time (ps)"); ax[1].legend()
ax[1].set_title("calibration tables")
plt.tight_layout(); plt.show()

def to_ps(raw):
    """raw array (n,4) -> delay in ps using the calibration tables."""
    raw = np.atleast_2d(raw)
    dc = ((raw[:, 2] - raw[:, 0]) & 0xFFFFFFFF).astype(np.int64)
    dc[dc >= 1 << 31] -= 1 << 32
    fs = raw[:, 1].astype(np.intp)
    fp = raw[:, 3].astype(np.intp)
    return dc * T_CLK - (lut_stop[fp] - lut_start[fs])

# %% [markdown]
# ## 4. Zero offset
# clk_wiz_1 and clk_wiz_2 are separate MMCMs with different routes into the
# delay lines, so start and stop have a fixed skew. Measure it at the base phase
# and subtract it: every known delay below is relative to this point.
# It also measures which way a phase step moves the stop edge (SIGN).

# %%
set_phase(BASE_STEPS)
d_base = to_ps(collect(2000))
D0 = np.median(d_base)
print(f"delay at base phase ({BASE_STEPS} steps = {BASE_STEPS*STEP_PS:.1f} ps): "
      f"{D0:.1f} ps  (std {d_base.std():.1f} ps)")
def rel_ps(d):
    """delay relative to the base point, unwrapped into -T_TEST/2 .. +T_TEST/2"""
    return np.mod(d - D0 + T_TEST / 2, T_TEST) - T_TEST / 2

# Which way does a positive PSINCDEC step move the stop edge on this MMCM?
# Probe +56 steps (1 ns) and set SIGN from the measured direction.
set_phase(BASE_STEPS + 56)
probe = np.median(rel_ps(to_ps(collect(500))))
SIGN = 1 if probe > 0 else -1
print(f"+56 steps moved the delay by {probe:+.1f} ps -> SIGN = {SIGN:+d}")
print(f"static skew start->stop: {D0 - SIGN*BASE_STEPS*STEP_PS:.1f} ps")

# %% [markdown]
# ## 5. Known delays: table
# Each row moves the stop signal by a known number of phase steps and takes
# 500 measurements. Delays cross many coarse periods (4 ns each), so this checks
# coarse + fine together.

# %%
N_PT = 500
step_list = [0, 1, 2, 5, 10, 28, 56, 112, 224, 448, 1120, 2240]
rows = []
print(f"{'#':>2} | {'steps':>5} | {'known (ps)':>10} | {'measured (ps)':>13} | {'std (ps)':>8} | "
      f"{'error (ps)':>10} | {'coarse cycles':>13} | check")
for i, s in enumerate(step_list, 1):
    set_phase(BASE_STEPS + s)
    raw = collect(N_PT)
    m = rel_ps(to_ps(raw))
    known = SIGN * s * STEP_PS
    err = m.mean() - known
    dc = np.median((raw[:, 2] - raw[:, 0]) & 0xFFFFFFFF)
    ok = abs(err) < max(30.0, 3 * m.std() / np.sqrt(N_PT) + 20)
    rows.append((s, known, m.mean(), m.std(), err))
    print(f"{i:2d} | {s:5d} | {known:10.1f} | {m.mean():13.1f} | {m.std():8.1f} | "
          f"{err:+10.1f} | {dc:13.0f} | {'PASS' if ok else 'CHECK'}")

rows = np.array(rows)
slope = np.polyfit(rows[:, 1], rows[:, 2], 1)[0]
print(f"\nslope measured/known = {slope:.4f}  (1.000 is ideal)")
if slope < 0:
    print("Shift direction reversed: re-run section 4 (it measures SIGN).")

# %% [markdown]
# ## 6. Fine sweep across a coarse boundary
# 2-step increments (about 36 ps) over about 6 ns. The residual plot shows the
# remaining nonlinearity of the fine lines after calibration.

# %%
sweep = np.arange(0, 340, 2)
known, meas, sd = [], [], []
for s in sweep:
    set_phase(BASE_STEPS + s)
    m = rel_ps(to_ps(collect(200)))
    known.append(SIGN * s * STEP_PS); meas.append(m.mean()); sd.append(m.std())
known, meas, sd = map(np.array, (known, meas, sd))

fig, ax = plt.subplots(2, 1, figsize=(10, 6), sharex=True)
ax[0].plot(known, meas, ".", label="measured")
ax[0].plot(known, known, "k--", lw=0.8, label="ideal")
ax[0].set_ylabel("measured delay (ps)"); ax[0].legend()
ax[1].errorbar(known, meas - known, yerr=sd / np.sqrt(200), fmt=".")
ax[1].axhline(0, color="k", lw=0.8)
ax[1].set_xlabel("known delay (ps)"); ax[1].set_ylabel("error (ps)")
plt.tight_layout(); plt.show()
print(f"error over sweep: mean {np.mean(meas-known):+.1f} ps, "
      f"RMS {np.sqrt(np.mean((meas-known)**2)):.1f} ps, max |err| {np.max(np.abs(meas-known)):.1f} ps")

# %% [markdown]
# ## 7. Single-shot precision
# Spread of individual measurements at one fixed delay. It includes the jitter of
# the test signals (two MMCMs fed by FCLK), so the TDC alone is at least this good.

# %%
set_phase(BASE_STEPS + 100)
d = rel_ps(to_ps(collect(5000)))
print(f"known {SIGN*100*STEP_PS:.1f} ps: mean {d.mean():.1f} ps, single-shot RMS {d.std():.1f} ps")
plt.figure(figsize=(7, 3))
plt.hist(d, bins=60)
plt.xlabel("measured delay relative to base (ps)"); plt.ylabel("count")
plt.tight_layout(); plt.show()

# %% [markdown]
# ## 8. Custom delay and reset
# Set any delay in ps (rounded to the nearest phase step), then return to
# normal mode (inputs from the E1 pins) at the end.

# %%
WANT_PS = 12345.0
s = int(round(WANT_PS / STEP_PS))
set_phase(BASE_STEPS + SIGN * s)
m = rel_ps(to_ps(collect(1000)))
print(f"asked {WANT_PS:.1f} ps -> {s} steps = {s*STEP_PS:.1f} ps known, measured {m.mean():.1f} ± {m.std():.1f} ps")

# %%
set_phase(0)
regs.write(CTRL, 0)          # test mode off: TDC inputs from start_in / stop_in pins
print(status())
