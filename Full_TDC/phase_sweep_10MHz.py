# %% [markdown]
# # TDC check: 10 MHz start vs the same 10 MHz shifted 0° … 270°
#
# * **Start** = 10 MHz square wave from clk_wiz_1
# * **Stop**  = the same 10 MHz wave from clk_wiz_2, phase-shifted by φ
#
# One period of 10 MHz is 100 ns, so the expected delay is
#
# `expected delay = φ / 360° × 100 ns`   (90° = 25 ns, 180° = 50 ns, 270° = 75 ns)
#
# The phase is set with the MMCM fine phase shift: 1 step = 17.857 ps,
# so 1° = 277.8 ps = 15.56 steps. No rebuild needed: same `full_tdc.bit` / `.hwh`.

# %%
from pynq import Overlay, MMIO
import numpy as np
import time
import matplotlib.pyplot as plt

ol = Overlay("full_tdc.bit")
REG_BANK = "reg_bank_0" if "reg_bank_0" in ol.ip_dict else next(k for k in ol.ip_dict if "reg" in k.lower())
regs = MMIO(ol.ip_dict[REG_BANK]["phys_addr"], 0x80)

STATUS, ST_C, ST_F, SP_C, SP_F, PS_POS, PS_STAT = 0x00, 0x04, 0x08, 0x0C, 0x10, 0x14, 0x18
CTRL, PS_TARGET = 0x40, 0x44
ARM, SOFT_RST, TEST_MODE = 1, 2, 4

T_CLK   = 4000.0                   # ps, 250 MHz TDC clock
F_TEST  = 10e6                     # Hz, start and stop frequency
T_TEST  = 1e12 / F_TEST            # ps, 100 ns
F_VCO   = 1000e6                   # Hz, clk_wiz_2 VCO
STEP_PS = 1e12 / (56 * F_VCO)      # 17.857 ps per phase step
STEPS_PER_DEG = T_TEST / 360 / STEP_PS
print(f"1 step = {STEP_PS:.3f} ps, 1 degree = {T_TEST/360:.1f} ps = {STEPS_PER_DEG:.2f} steps")

def s32(x):
    return x - (1 << 32) if x & 0x80000000 else x

def set_steps(n, timeout=2.0):
    regs.write(PS_TARGET, int(n) & 0xFFFFFFFF)
    t0 = time.time()
    while (regs.read(PS_STAT) >> 2) & 1:
        if time.time() - t0 > timeout:
            raise RuntimeError("phase shift did not finish")
    return s32(regs.read(PS_POS))

def collect(n, timeout=0.05):
    out = []
    while len(out) < n:
        regs.write(CTRL, TEST_MODE)
        regs.write(CTRL, TEST_MODE | ARM)
        t0 = time.time()
        while not (regs.read(STATUS) >> 31) & 1:
            if time.time() - t0 > timeout:
                break
        else:
            out.append((regs.read(ST_C), regs.read(ST_F), regs.read(SP_C), regs.read(SP_F)))
    return np.array(out, dtype=np.int64)

# reset, test mode on, phase back to 0
regs.write(CTRL, SOFT_RST | TEST_MODE); regs.write(CTRL, TEST_MODE)
set_steps(0)
s, p = regs.read(STATUS), regs.read(PS_STAT)
NTAPS = (s >> 16) & 0xFFF
print(f"TDC clock locked {(s>>30)&1}, clk_wiz_1 locked {p&1}, clk_wiz_2 locked {(p>>1)&1}, taps {NTAPS}")

# %% [markdown]
# ## Calibrate the fine delay lines (3 s)
# Each CARRY4 tap has a different delay, so 20 000 random hits are used to
# measure every tap's width. This turns the fine code into picoseconds.

# %%
cal = collect(20000)

def build_lut(codes):
    h = np.bincount(np.asarray(codes).astype(np.intp), minlength=NTAPS + 1).astype(float)
    w = T_CLK * h / h.sum()
    return np.cumsum(w) - w / 2

lut_start = build_lut(cal[:, 1])
lut_stop  = build_lut(cal[:, 3])
print(f"start: {np.count_nonzero(np.bincount(cal[:,1].astype(np.intp)))} taps per 4 ns, "
      f"stop: {np.count_nonzero(np.bincount(cal[:,3].astype(np.intp)))} taps per 4 ns")

def to_ps(raw):
    """delay = coarse cycles x 4 ns - (fine time stop - fine time start)"""
    dc = ((raw[:, 2] - raw[:, 0]) & 0xFFFFFFFF).astype(np.int64)
    dc[dc >= 1 << 31] -= 1 << 32
    return dc * T_CLK - (lut_stop[raw[:, 3].astype(np.intp)] - lut_start[raw[:, 1].astype(np.intp)])

# Which way does a +step move the stop edge? (+1: later, -1: earlier)
set_steps(0);  a = np.median(to_ps(collect(500)))
set_steps(56); b = np.median(to_ps(collect(500)))
SIGN = 1 if np.mod(b - a + T_TEST / 2, T_TEST) - T_TEST / 2 > 0 else -1
print(f"phase step direction: SIGN = {SIGN:+d}")

# %% [markdown]
# ## Phase sweep 0° … 270°
# For every phase: move the stop wave, take 500 measurements.
#
# * **raw delay**: what the TDC reads directly (start edge → next stop edge)
# * **delay − 0°**: raw delay minus the reading at 0°. The two clock wizards
#   are separate MMCMs, so at "0°" their outputs are not exactly aligned
#   (a fixed skew). Subtracting the 0° reading removes that skew.
# * **std**: spread of single readings (single-shot precision)
# * **error**: (delay − 0°) − expected

# %%
N = 500
phases = np.arange(0, 271, 15)                 # 0, 15, 30 ... 270 degrees
rows = []
d0 = None
print(f"{'phase':>6} | {'steps':>6} | {'expected (ns)':>13} | {'raw delay (ns)':>14} | "
      f"{'delay-0deg (ns)':>15} | {'std (ps)':>8} | {'error (ps)':>10} | check")
for ph in phases:
    n = int(round(ph * STEPS_PER_DEG))
    set_steps(SIGN * n)                          # stop wave moves later by ph degrees
    d = to_ps(collect(N))
    if d0 is None:
        d0 = np.median(d)                        # fixed skew at 0 degrees
    rel = np.mod(d - d0 + T_TEST / 8, T_TEST) - T_TEST / 8
    expected = n * STEP_PS                       # exact, from the whole steps used
    err = rel.mean() - expected
    ok = abs(err) < 50
    rows.append((ph, expected, rel.mean(), rel.std(), err))
    print(f"{ph:5d}° | {n:6d} | {expected/1000:13.3f} | {np.median(d)/1000:14.3f} | "
          f"{rel.mean()/1000:15.3f} | {rel.std():8.1f} | {err:+10.1f} | {'PASS' if ok else 'CHECK'}")

rows = np.array(rows)
print(f"\nfixed skew between the two clock wizards at 0 deg: {d0/1000:.3f} ns")
print(f"error: mean {rows[:,4].mean():+.1f} ps, RMS {np.sqrt(np.mean(rows[:,4]**2)):.1f} ps, "
      f"max |err| {np.abs(rows[:,4]).max():.1f} ps;  typical std {np.median(rows[:,3]):.1f} ps")

# %%
fig, ax = plt.subplots(2, 1, figsize=(9, 6), sharex=True)
ax[0].plot(rows[:, 0], rows[:, 2] / 1000, "o", label="measured (delay − 0°)")
ax[0].plot(rows[:, 0], rows[:, 1] / 1000, "k--", lw=0.8, label="expected = φ/360 × 100 ns")
ax[0].set_ylabel("delay (ns)"); ax[0].legend(); ax[0].grid(alpha=0.3)
ax[1].errorbar(rows[:, 0], rows[:, 4], yerr=rows[:, 3], fmt="o", capsize=3)
ax[1].axhline(0, color="k", lw=0.8)
ax[1].set_xlabel("phase of stop relative to start (degrees)"); ax[1].set_ylabel("error (ps)")
ax[1].set_xticks(np.arange(0, 271, 45)); ax[1].grid(alpha=0.3)
plt.tight_layout(); plt.show()

# %%
set_steps(0)
regs.write(CTRL, 0)      # back to normal mode (inputs from start_in / stop_in pins)
