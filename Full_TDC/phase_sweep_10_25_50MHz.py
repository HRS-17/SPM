# %% [markdown]
# # TDC check at 10, 25 and 50 MHz: start vs the same wave shifted 0° … 270°
#
# * **Start** = square wave from clk_wiz_1 (clk_out1 = 10, clk_out2 = 25, clk_out3 = 50 MHz)
# * **Stop**  = the same frequency from clk_wiz_2, phase-shifted by φ
# * `ctrl[4:3]` selects the frequency: 0 = 10 MHz, 1 = 25 MHz, 2 = 50 MHz
#
# `expected delay = φ / 360° × period`
#
# | f | period | 90° | 180° | 270° | 1° |
# |---|---|---|---|---|---|
# | 10 MHz | 100 ns | 25 ns | 50 ns | 75 ns | 277.8 ps |
# | 25 MHz | 40 ns | 10 ns | 20 ns | 30 ns | 111.1 ps |
# | 50 MHz | 20 ns | 5 ns | 10 ns | 15 ns | 55.6 ps |
#
# One phase step = 1/56 of the clk_wiz_2 VCO period (17.857 ps at 1000 MHz) and
# moves all three stop outputs together. Needs the bitstream with the 25/50 MHz
# outputs (see README).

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
# Bitstream with ONE output (clk_out1) on clk_wiz_1/2? Put its frequency here.
# Set to None for the bitstream with clk_out1/2/3 = 10/25/50 MHz.
SINGLE_CLOCK = 25e6
FREQS = {SINGLE_CLOCK: 0} if SINGLE_CLOCK else {10e6: 0, 25e6: 1, 50e6: 2}   # frequency -> ctrl[4:3] code
F0, T0 = next(iter(FREQS)), 1e12 / next(iter(FREQS))   # first frequency and its period (ps)

T_CLK   = 4000.0                   # ps, 250 MHz TDC clock
F_VCO   = 1000e6                   # Hz, clk_wiz_2 VCO (check MMCM Settings)
STEP_PS = 1e12 / (56 * F_VCO)      # 17.857 ps per phase step
print(f"1 step = {STEP_PS:.3f} ps")

def s32(x):
    return x - (1 << 32) if x & 0x80000000 else x

def set_steps(n, timeout=2.0):
    regs.write(PS_TARGET, int(n) & 0xFFFFFFFF)
    t0 = time.time()
    while (regs.read(PS_STAT) >> 2) & 1:
        if time.time() - t0 > timeout:
            raise RuntimeError("phase shift did not finish")
    return s32(regs.read(PS_POS))

MODE = TEST_MODE                   # current ctrl bits (test mode + frequency)
def select_freq(f):
    global MODE
    MODE = TEST_MODE | (FREQS[f] << 3)
    regs.write(CTRL, MODE)
    time.sleep(0.01)
    if not SINGLE_CLOCK:
        assert ((regs.read(STATUS) >> 2) & 3) == FREQS[f], "frequency select not seen (old bitstream?)"

def collect(n, timeout=0.05):
    out = []
    while len(out) < n:
        regs.write(CTRL, MODE)
        regs.write(CTRL, MODE | ARM)
        t0 = time.time()
        while not (regs.read(STATUS) >> 31) & 1:
            if time.time() - t0 > timeout:
                break
        else:
            out.append((regs.read(ST_C), regs.read(ST_F), regs.read(SP_C), regs.read(SP_F)))
    return np.array(out, dtype=np.int64)

regs.write(CTRL, SOFT_RST | TEST_MODE); regs.write(CTRL, TEST_MODE)
set_steps(0)
s, p = regs.read(STATUS), regs.read(PS_STAT)
NTAPS = (s >> 16) & 0xFFF
print(f"TDC clock locked {(s>>30)&1}, clk_wiz_1 locked {p&1}, clk_wiz_2 locked {(p>>1)&1}, taps {NTAPS}")

# %% [markdown]
# ## Calibrate the fine delay lines (once, 3 s)

# %%
select_freq(F0)
cal = collect(20000)

def build_lut(codes):
    h = np.bincount(np.asarray(codes).astype(np.intp), minlength=NTAPS + 1).astype(float)
    w = T_CLK * h / h.sum()
    return np.cumsum(w) - w / 2

lut_start = build_lut(cal[:, 1])
lut_stop  = build_lut(cal[:, 3])

def to_ps(raw):
    """delay = coarse cycles x 4 ns - (fine time stop - fine time start)"""
    dc = ((raw[:, 2] - raw[:, 0]) & 0xFFFFFFFF).astype(np.int64)
    dc[dc >= 1 << 31] -= 1 << 32
    return dc * T_CLK - (lut_stop[raw[:, 3].astype(np.intp)] - lut_start[raw[:, 1].astype(np.intp)])

def circ_median(d, T):
    """centre of readings that may wrap at one period (e.g. some at 0.1 ns, some at T-0.1 ns)"""
    ang = np.angle(np.mean(np.exp(2j * np.pi * d / T)))
    c = np.mod(ang / (2 * np.pi) * T, T)
    return c + np.median(np.mod(d - c + T / 2, T) - T / 2)

# Which way does a +step move the stop edge? (+1: later, -1: earlier)
set_steps(0);  a = circ_median(to_ps(collect(500)), T0)
set_steps(56); b = circ_median(to_ps(collect(500)), T0)
SIGN = 1 if np.mod(b - a + T0 / 2, T0) - T0 / 2 > 0 else -1
print(f"phase step direction: SIGN = {SIGN:+d}")

# %% [markdown]
# ## Phase sweep 0° … 270° at each frequency
# * **expected delay**: φ/360 × period (from the whole phase steps sent)
# * **measured delay**: average TDC reading minus the reading at 0° (removes the
#   fixed skew between the two clock wizards, printed under each table)
# * **error**: measured − expected

# %%
N = 500
phases = np.arange(0, 271, 15)
results = {}

for f in FREQS:
    T = 1e12 / f                                  # period in ps
    steps_per_deg = T / 360 / STEP_PS
    select_freq(f)
    print(f"\n=== {f/1e6:.0f} MHz  (period {T/1000:.0f} ns, 1° = {T/360:.1f} ps = {steps_per_deg:.2f} steps) ===")
    print(f"{'phase':>6} | {'expected delay (ns)':>19} | {'measured delay (ns)':>19} | {'error (ps)':>10}")
    print("-" * 64)
    rows, d0 = [], None
    for ph in phases:
        n = int(round(ph * steps_per_deg))
        set_steps(SIGN * n)
        d = to_ps(collect(N))
        if d0 is None:
            d0 = circ_median(d, T)                # fixed skew at 0 degrees
        rel = np.mod(d - d0 + T / 8, T) - T / 8   # unwrap into -T/8 .. 7T/8
        expected = n * STEP_PS
        err = rel.mean() - expected
        rows.append((ph, expected, rel.mean(), rel.std(), err))
        print(f"{ph:5d}° | {expected/1000:19.3f} | {rel.mean()/1000:19.3f} | {err:+10.1f}")
    rows = np.array(rows)
    results[f] = rows
    print(f"fixed skew at 0°: {d0/1000:.3f} ns")
    print(f"error: mean {rows[:,4].mean():+.1f} ps, RMS {np.sqrt(np.mean(rows[:,4]**2)):.1f} ps, "
          f"max |err| {np.abs(rows[:,4]).max():.1f} ps;  typical std {np.median(rows[:,3]):.1f} ps")
    set_steps(0)

# %% [markdown]
# ## 25 MHz in detail: raw fine codes, coarse cycles, and the skew correction
# * **start_fine / stop_fine**: median ones-count of each delay line (0 … 384 taps)
# * **t_start / t_stop**: those codes converted to ps with the calibration tables
# * **coarse**: most common `stop_coarse − start_coarse` (whole 4 ns cycles)
# * **with skew**: `coarse × 4 ns − (t_stop − t_start)`, straight from the TDC
# * **skew corrected**: the same reading minus the fixed skew measured at 0°
#
# The fine codes change from capture to capture (each hit lands at a random point of
# the 4 ns clock), so the table shows medians; the delay stays steady.

# %%
f = 25e6
T = 1e12 / f
steps_per_deg = T / 360 / STEP_PS
select_freq(f)

def dc_of(raw):
    dc = ((raw[:, 2] - raw[:, 0]) & 0xFFFFFFFF).astype(np.int64)
    dc[dc >= 1 << 31] -= 1 << 32
    return dc

print(f"=== 25 MHz detail (period {T/1000:.0f} ns) ===")
hdr = (f"{'phase':>5} | {'start_fine':>10} | {'stop_fine':>9} | {'t_start ps':>10} | {'t_stop ps':>9} | "
       f"{'coarse':>6} | {'with skew (ns)':>14} | {'skew corr. (ns)':>15} | {'expected (ns)':>13} | {'error (ps)':>10}")
print(hdr); print("-" * len(hdr))

detail, skew = [], None
for ph in phases:
    n = int(round(ph * steps_per_deg))
    set_steps(SIGN * n)
    raw = collect(N)
    d = to_ps(raw)
    if skew is None:
        skew = circ_median(d, T)                       # fixed skew = reading at 0°
    with_skew = circ_median(d, T)
    corrected = np.mod(d - skew + T / 8, T) - T / 8    # same unwrapping as the sweep
    sf, pf = int(np.median(raw[:, 1])), int(np.median(raw[:, 3]))
    dc = dc_of(raw); vals, cnt = np.unique(dc, return_counts=True); coarse = int(vals[cnt.argmax()])
    expected = n * STEP_PS
    err = corrected.mean() - expected
    detail.append((ph, sf, pf, lut_start[sf], lut_stop[pf], coarse, with_skew, corrected.mean(), expected, err))
    print(f"{ph:4d}° | {sf:10d} | {pf:9d} | {lut_start[sf]:10.1f} | {lut_stop[pf]:9.1f} | {coarse:6d} | "
          f"{with_skew/1000:14.3f} | {corrected.mean()/1000:15.3f} | {expected/1000:13.3f} | {err:+10.1f}")

detail = np.array(detail)
print(f"\nfixed clock skew (reading at 0°): {skew/1000:.3f} ns  → subtracted from every row")
print(f"error after correction: mean {detail[:,9].mean():+.1f} ps, RMS {np.sqrt(np.mean(detail[:,9]**2)):.1f} ps")
set_steps(0)

# %%
fig, ax = plt.subplots(2, 1, figsize=(9, 7), sharex=True)
for f, rows in results.items():
    lbl = f"{f/1e6:.0f} MHz"
    ax[0].plot(rows[:, 0], rows[:, 2] / 1000, "o", ms=4, label=f"{lbl} measured")
    ax[0].plot(rows[:, 0], rows[:, 1] / 1000, "k--", lw=0.6)
    ax[1].errorbar(rows[:, 0], rows[:, 4], yerr=rows[:, 3], fmt="o-", ms=4, capsize=2, label=lbl)
ax[0].set_ylabel("delay (ns)"); ax[0].legend(); ax[0].grid(alpha=0.3)
ax[0].set_title("measured (dots) vs expected φ/360 × period (dashed)")
ax[1].axhline(0, color="k", lw=0.8)
ax[1].set_xlabel("phase of stop relative to start (degrees)"); ax[1].set_ylabel("error (ps)")
ax[1].set_xticks(np.arange(0, 271, 45)); ax[1].legend(); ax[1].grid(alpha=0.3)
plt.tight_layout(); plt.show()

print(f"{'f':>7} | {'mean err (ps)':>13} | {'RMS err (ps)':>12} | {'max |err| (ps)':>14} | {'std (ps)':>8}")
for f, rows in results.items():
    print(f"{f/1e6:5.0f} MHz | {rows[:,4].mean():+13.1f} | {np.sqrt(np.mean(rows[:,4]**2)):12.1f} | "
          f"{np.abs(rows[:,4]).max():14.1f} | {np.median(rows[:,3]):8.1f}")

# %% [markdown]
# ## Jitter: spread of single-shot START→STOP readings at a fixed delay
# * STOP is held at 90° (well away from the 0° wrap), 5000 captures per frequency
# * **std** = RMS jitter of one measurement (both clocks + TDC resolution together)
# * **robust std** = 1.4826 × median absolute deviation (ignores rare outliers)
# * **p-p** = 0.1 % … 99.9 % range

# %%
NJ, PH_J = 5000, 90
jit = {}
print(f"{'f':>7} | {'mean (ns)':>9} | {'std (ps)':>8} | {'robust std (ps)':>15} | {'p-p (ps)':>8}")
print("-" * 60)
for f in FREQS:
    T = 1e12 / f
    select_freq(f)
    set_steps(SIGN * int(round(PH_J * T / 360 / STEP_PS)))
    d = to_ps(collect(NJ))
    c = circ_median(d, T)
    dev = np.mod(d - c + T / 2, T) - T / 2           # deviation from the centre, in ps
    jit[f] = dev
    rstd = 1.4826 * np.median(np.abs(dev - np.median(dev)))
    pp = np.percentile(dev, 99.9) - np.percentile(dev, 0.1)
    print(f"{f/1e6:5.0f} MHz | {c/1000:9.3f} | {dev.std():8.1f} | {rstd:15.1f} | {pp:8.1f}")
set_steps(0)

fig, ax = plt.subplots(figsize=(8, 4))
for f, dev in jit.items():
    ax.hist(dev, bins=np.arange(-150, 151, 5), histtype="step", lw=1.5, label=f"{f/1e6:.0f} MHz, σ = {dev.std():.1f} ps")
ax.set_xlabel("deviation from mean delay (ps)"); ax.set_ylabel("captures")
ax.set_title(f"single-shot jitter at {PH_J}°  ({NJ} captures)"); ax.legend(); ax.grid(alpha=0.3)
plt.tight_layout(); plt.show()

# %%
set_steps(0)
regs.write(CTRL, 0)      # back to normal mode (inputs from start_in / stop_in pins)
