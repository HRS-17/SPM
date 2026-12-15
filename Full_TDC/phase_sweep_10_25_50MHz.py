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
SINGLE_CLOCK = None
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
    out, misses = [], 0
    while len(out) < n:
        regs.write(CTRL, MODE)
        regs.write(CTRL, MODE | ARM)
        t0 = time.time()
        while not (regs.read(STATUS) >> 31) & 1:
            if time.time() - t0 > timeout:
                break
        else:
            out.append((regs.read(ST_C), regs.read(ST_F), regs.read(SP_C), regs.read(SP_F)))
            misses = 0
            continue
        misses += 1                        # no result in time: give up after 20 in a row
        if misses >= 20:
            st = regs.read(STATUS) & 3
            raise RuntimeError(f"no measurement in 20 tries (got {len(out)} of {n}): "
                               + {1: "no START edge arrived", 2: "START arrived but no STOP"}.get(st, f"state {st}"))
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
# ## Pulse pair: reduce the errors (calibration + even sampling)
# Two things limit the accuracy:
# 1. **Calibration hits.** The table above uses 20 000 hits (~90 per tap), which leaves
#    about ±14 ps uncertainty in the middle of the 4 ns window. 200 000 hits → ±4.5 ps,
#    1 000 000 → ±2 ps.
# 2. **Even sampling.** The delay-line nonlinearity only averages out if START lands evenly
#    across the 4 ns clock cycle. The test clock and the TDC clock drift slowly against each
#    other and the notebook captures at a steady rate, so landing points can bunch up.
#    A random wait of up to `RAND_US` µs before each arm breaks that up.
#
# This cell recalibrates with pulse-pair hits (replaces `lut_start` / `lut_stop`), plots
# DNL / INL, and checks how evenly START lands with and without the random wait.

# %%
PP, T_PP = 3, 40000.0                       # ctrl[4:3] code, START/STOP clock period (ps)
MODE = TEST_MODE | (PP << 3)
regs.write(CTRL, MODE); time.sleep(0.01)
assert ((regs.read(STATUS) >> 2) & 3) == PP, "pulse-pair mode not seen (rebuild with pulse_pair.v)"

RAND_US = 0                                 # random wait before each arm (µs); 0 = off (landing was even without it)
NCAL = 200_000                              # calibration hits (1_000_000 for the best table)

def collect_r(n, rand_us=RAND_US, timeout=0.05):
    """collect() with a random wait before each arm, so START lands evenly in the 4 ns cycle"""
    out, misses = [], 0
    while len(out) < n:
        if rand_us:
            t_end = time.perf_counter() + np.random.uniform(0, rand_us) * 1e-6
            while time.perf_counter() < t_end:
                pass
        regs.write(CTRL, MODE)
        regs.write(CTRL, MODE | ARM)
        t0 = time.time()
        while not (regs.read(STATUS) >> 31) & 1:
            if time.time() - t0 > timeout:
                break
        else:
            out.append((regs.read(ST_C), regs.read(ST_F), regs.read(SP_C), regs.read(SP_F)))
            misses = 0
            continue
        misses += 1                        # no result in time: give up after 20 in a row
        if misses >= 20:
            st = regs.read(STATUS) & 3
            raise RuntimeError(f"no measurement in 20 tries (got {len(out)} of {n}): "
                               + {1: "no START edge arrived", 2: "START arrived but no STOP"}.get(st, f"state {st}"))
    return np.array(out, dtype=np.int64)

# --- 1. recalibrate with many hits ---
set_steps(SIGN * int(round(90 * T_PP / 360 / STEP_PS)))
t0 = time.time()
cal_pp = collect_r(NCAL)
print(f"{len(cal_pp)} calibration hits in {time.time() - t0:.0f} s")
lut_start = build_lut(cal_pp[:, 1])
lut_stop  = build_lut(cal_pp[:, 3])

fig, ax = plt.subplots(2, 1, figsize=(9, 6), sharex=True)
for name, col in (("START", 1), ("STOP", 3)):
    h = np.bincount(cal_pp[:, col].astype(np.intp), minlength=NTAPS + 1).astype(float)
    used = np.nonzero(h)[0]; lo, hi = used[0], used[-1]
    hh = h[lo:hi + 1]
    dnl = hh / hh.mean() - 1                # bin width / average bin width - 1, in LSB
    inl = np.cumsum(dnl)
    print(f"{name:5}: codes {lo}..{hi} ({len(hh)}), mean LSB {T_CLK/len(hh):.1f} ps, "
          f"DNL {dnl.min():+.2f} .. {dnl.max():+.2f} LSB, INL {inl.min():+.2f} .. {inl.max():+.2f} LSB, "
          f"empty codes {int(np.sum(hh == 0))}")
    ax[0].plot(np.arange(lo, hi + 1), dnl, lw=0.8, label=name)
    ax[1].plot(np.arange(lo, hi + 1), inl, lw=0.8, label=name)
ax[0].set_ylabel("DNL (LSB)"); ax[1].set_ylabel("INL (LSB)"); ax[1].set_xlabel("fine code")
for a in ax: a.grid(alpha=0.3); a.legend()
ax[0].set_title(f"code density, {len(cal_pp)} hits per channel")
plt.tight_layout(); plt.show()

# --- 2. does START land evenly across the 4 ns cycle? ---
for r in (0, RAND_US):
    raw = collect_r(4000, rand_us=r)
    h, _ = np.histogram(lut_start[raw[:, 1].astype(np.intp)], bins=16, range=(0, T_CLK))
    chi2 = np.sum((h - h.mean()) ** 2 / h.mean())
    print(f"random wait {r:4d} µs: hits per 250 ps slot min {h.min()}, max {h.max()} "
          f"(even = {h.mean():.0f}), chi² = {chi2:.0f}  ({'even' if chi2 < 35 else 'BUNCHED'}; ≈15 when even)")
set_steps(0)

# %% [markdown]
# ## Pulse pair: trustable START/STOP from one clock wizard (`ctrl[4:3] = 3`)
# * START = one rising edge from clk_wiz_2/clk_out4 (25 MHz, not phase-shifted)
# * STOP  = one rising edge from clk_wiz_2/clk_out5 (25 MHz, phase-shifted by φ),
#   launched k = 1 or 2 periods after START → STOP **always comes after START**
# * one START and one STOP per arm, so every capture pairs the right two edges
# * **k**: whole 40 ns periods between the edges (removed, they are exact)
# * **with skew** = reading − k × 40 ns = φ + skew, signed (no wrap at 0°)
# * **skew** = the with-skew value at 0° (negative = STOP clock edge is early)
# * **skew corr.** = with skew − skew; **error** = skew corr. − expected
# * needs the bitstream with `pulse_pair.v` (README: "Pulse pair")

# %%
PP, T_PP = 3, 40000.0                       # ctrl[4:3] code, START/STOP clock period (ps)
MODE = TEST_MODE | (PP << 3)
regs.write(CTRL, MODE); time.sleep(0.01)
assert ((regs.read(STATUS) >> 2) & 3) == PP, "pulse-pair mode not seen (rebuild with pulse_pair.v)"
steps_per_deg = T_PP / 360 / STEP_PS
pp_phases = np.arange(0, 360, 15)
NPP = 2000                                  # captures per phase (random wait from the cell above)

def coarse_mode(raw):
    dc = ((raw[:, 2] - raw[:, 0]) & 0xFFFFFFFF).astype(np.int64)
    dc[dc >= 1 << 31] -= 1 << 32
    v, c = np.unique(dc, return_counts=True)
    return int(v[c.argmax()])

print(f"=== pulse pair, 25 MHz clocks from clk_wiz_2 (period {T_PP/1000:.0f} ns) ===")
hdr = (f"{'phase':>5} | {'start_fine':>10} | {'stop_fine':>9} | {'t_start ps':>10} | {'t_stop ps':>9} | "
       f"{'coarse':>6} | {'k':>3} | {'with skew (ns)':>14} | {'skew corr. (ns)':>15} | {'expected (ns)':>13} | {'error (ps)':>10}")
print(hdr); print("-" * len(hdr))

pp_rows, pp_skew = [], None
for ph in pp_phases:
    n = int(round(ph * steps_per_deg))
    set_steps(SIGN * n)
    raw = collect_r(NPP)
    d = to_ps(raw)                                   # full START -> STOP time, always > 0
    expected = n * STEP_PS
    k = np.round((d - expected) / T_PP)              # whole periods (1 or 2), exact
    phi = d - k * T_PP                               # φ + skew, signed
    if pp_skew is None:
        pp_skew = phi.mean()                         # fixed skew = reading at 0°
    corr = phi - pp_skew
    err = corr.mean() - expected
    sf, pf = int(np.median(raw[:, 1])), int(np.median(raw[:, 3]))
    pp_rows.append((ph, sf, pf, coarse_mode(raw), np.median(k), phi.mean(), corr.mean(), expected, err, corr.std()))
    print(f"{ph:4d}° | {sf:10d} | {pf:9d} | {lut_start[sf]:10.1f} | {lut_stop[pf]:9.1f} | {coarse_mode(raw):6d} | "
          f"{np.median(k):3.0f} | {phi.mean()/1000:14.3f} | {corr.mean()/1000:15.3f} | {expected/1000:13.3f} | {err:+10.1f}")

pp_rows = np.array(pp_rows)
print(f"\nfixed START/STOP skew (same clock wizard): {pp_skew:+.1f} ps "
      f"({'STOP early' if pp_skew < 0 else 'STOP late'})  → subtracted from every row")
print(f"error after correction: mean {pp_rows[:,8].mean():+.1f} ps, RMS {np.sqrt(np.mean(pp_rows[:,8]**2)):.1f} ps, "
      f"max |err| {np.abs(pp_rows[:,8]).max():.1f} ps;  typical std {np.median(pp_rows[:,9]):.1f} ps")
set_steps(0)

# %% [markdown]
# ## Pulse pair with both corrections (skew from whole-ns points + phase-step table)
# The whole-ns test showed the TDC is linear to about ±2.5 ps; two errors come from the
# test source, not the TDC:
# 1. **0° reference bias (~ +13 ps).** At φ ≈ 0 the STOP clock edge comes only ~0.1 ns after
#    a START clock edge of the same clock wizard. So the skew is taken as the **average over
#    whole-ns points 2 … 36 ns** (n = multiples of 56 steps), not at 0°.
# 2. **Uneven phase steps.** The 56 fine steps inside each 1 ns VCO period are not all
#    17.857 ps. `ps_corr[j]` (j = 0 … 55) = true shift − j × 17.857 ps, measured at base
#    delays 10, 20, 30 ns (each relative to its own whole-ns point, so ps_corr[0] = 0 and
#    slow drift between measurements drops out) and averaged; it is added to `expected`.
#    Saved to `ps_corr.npy`.
#
# The sweep then prints the error **before** and **after** the step correction.
# Takes about 3 minutes (≈ 210 points × 2000 captures).

# %%
MODE = TEST_MODE | (PP << 3)                   # pulse-pair mode
regs.write(CTRL, MODE); time.sleep(0.01)

def pp_phi(n, m=NPP):
    """mean START->STOP time at n phase steps, whole 40 ns periods removed = φ + skew (ps)"""
    set_steps(SIGN * n)
    d = to_ps(collect_r(m))
    e = n * STEP_PS
    return (d - np.round((d - e) / T_PP) * T_PP).mean()

# --- 1. skew from whole-ns points (2, 4, ... 36 ns) ---
whole = np.arange(112, 56 * 37, 112)
sk = np.array([pp_phi(n) - n * STEP_PS for n in whole])
skew_w = sk.mean()
print(f"skew from {len(whole)} whole-ns points: {skew_w:+.1f} ps  (spread ±{sk.std():.1f} ps; "
      f"TDC linearity at whole ns)")

# --- 2. phase-step table: every step j inside one VCO period, at several base delays ---
BASES = (560, 1120, 1680)                       # 10, 20, 30 ns
dev = np.array([[pp_phi(b + j) - skew_w - (b + j) * STEP_PS for j in range(56)] for b in BASES])
dev = dev - dev[:, :1]                          # each base relative to its own j = 0 (whole-ns) point
ps_corr = dev.mean(axis=0)                      # shape of the step errors only; ps_corr[0] = 0
np.save("ps_corr.npy", ps_corr)
print(f"phase-step table: {ps_corr.min():+.1f} … {ps_corr.max():+.1f} ps; "
      f"agreement between base delays ±{dev.std(axis=0).mean():.1f} ps  (saved ps_corr.npy)")

fig, ax = plt.subplots(figsize=(9, 3.5))
for b, row in zip(BASES, dev):
    ax.plot(range(56), row, ".", ms=4, alpha=0.6, label=f"base {b * STEP_PS / 1000:.0f} ns")
ax.plot(range(56), ps_corr, "k-", lw=1.5, label="ps_corr (average)")
ax.set_xlabel("step inside one 1 ns VCO period (of 56)"); ax.set_ylabel("true − ideal shift (ps)")
ax.set_title("clock wizard fine phase steps"); ax.grid(alpha=0.3); ax.legend()
plt.tight_layout(); plt.show()

# --- 3. sweep again with both corrections ---
print(f"\n=== pulse pair, corrected (skew {skew_w:+.1f} ps from whole ns, step table ps_corr) ===")
hdr = (f"{'phase':>5} | {'expected (ns)':>13} | {'step j':>6} | {'step corr (ps)':>14} | "
       f"{'measured (ns)':>13} | {'error before (ps)':>17} | {'error after (ps)':>16}")
print(hdr); print("-" * len(hdr))
fin = []
for ph in pp_phases:
    n = int(round(ph * T_PP / 360 / STEP_PS))
    meas = pp_phi(n) - skew_w                   # skew removed
    exp0 = n * STEP_PS                          # ideal steps
    j = n % 56
    e_before = meas - exp0
    e_after = meas - (exp0 + ps_corr[j])        # true shift of these steps
    fin.append((ph, e_before, e_after))
    print(f"{ph:4d}° | {exp0/1000:13.3f} | {j:6d} | {ps_corr[j]:+14.1f} | {meas/1000:13.3f} | "
          f"{e_before:+17.1f} | {e_after:+16.1f}")
fin = np.array(fin)
for name, col in (("before step correction", 1), ("after step correction ", 2)):
    e = fin[:, col]
    print(f"{name}: mean {e.mean():+.1f} ps, RMS {np.sqrt(np.mean(e**2)):.1f} ps, max |err| {np.abs(e).max():.1f} ps")
set_steps(0)

# %% [markdown]
# ## Single-shot precision: delay-line steps vs clock jitter
# One measurement scatters by about 30 ps. Two independent parts add up (in quadrature):
# * **quantization**: a hit anywhere inside a delay-line step reads as that step's centre.
#   A step w ps wide adds w²/12 of variance, and wide steps are hit more often, so per line
#   σ_q² = Σ w³ / (12 × 4000 ps). Worked out from the calibration histogram, and compared
#   with what equal 17.5 ps steps would give.
# * **jitter**: everything else (clock wizard outputs, the 250 MHz TDC clock, noise in the lines):
#   σ_jitter = √(σ_measured² − σ_q,START² − σ_q,STOP²)
#
# Measured at 2, 10, 20, 30, 36 ns with 5000 captures each. If σ grows with the delay, the
# jitter comes from a clock drifting between START and STOP; if it is flat, it is per-edge noise.
# If quantization is the bigger part, fixing the wide steps is worth it; if jitter is, it is not.

# %%
MODE = TEST_MODE | (PP << 3)                   # pulse-pair mode
regs.write(CTRL, MODE); time.sleep(0.01)

def sigma_q(codes):
    """(σ from these step widths, σ if the same steps were all equal), in ps"""
    h = np.bincount(np.asarray(codes).astype(np.intp), minlength=NTAPS + 1).astype(float)
    w = T_CLK * h / h.sum()                     # width of every step (ps)
    lsb = T_CLK / np.count_nonzero(h)
    return np.sqrt(np.sum(w ** 3) / (12 * T_CLK)), lsb / np.sqrt(12)

qs, qs0 = sigma_q(cal_pp[:, 1])
qp, qp0 = sigma_q(cal_pp[:, 3])
q, q0 = np.hypot(qs, qp), np.hypot(qs0, qp0)
print(f"quantization  START {qs:.1f} ps (equal steps: {qs0:.1f}),  STOP {qp:.1f} ps ({qp0:.1f}),  "
      f"both {q:.1f} ps (equal steps: {q0:.1f})\n")

NJ = 5000
hdr = f"{'delay (ns)':>10} | {'σ measured (ps)':>15} | {'robust σ (ps)':>13} | {'σ quantization':>14} | {'σ jitter (ps)':>13}"
print(hdr); print("-" * len(hdr))
sj, phi20 = [], None
for n in (112, 560, 1120, 1680, 2016):
    set_steps(SIGN * n)
    d = to_ps(collect_r(NJ)); e = n * STEP_PS
    phi = d - np.round((d - e) / T_PP) * T_PP     # single shots, whole periods removed
    s = phi.std()
    r = 1.4826 * np.median(np.abs(phi - np.median(phi)))
    j = np.sqrt(max(s ** 2 - q ** 2, 0.0))
    sj.append((e, s, r, j))
    if n == 1120:
        phi20 = phi - phi.mean()
    print(f"{e/1000:10.1f} | {s:15.1f} | {r:13.1f} | {q:14.1f} | {j:13.1f}")
set_steps(0)
sj = np.array(sj)

slope = np.polyfit(sj[:, 0] / 1000, sj[:, 3], 1)[0]
jit = np.sqrt(np.mean(sj[:, 3] ** 2))
print(f"\njitter {jit:.1f} ps (change with delay {slope:+.2f} ps per ns → "
      f"{'grows: a clock drifts between START and STOP' if slope > 0.1 else 'flat: per-edge noise'})")
print(f"share of the variance: quantization {100 * q**2 / (q**2 + jit**2):.0f} %, jitter {100 * jit**2 / (q**2 + jit**2):.0f} %")
print(f"if every step were equal: single shot ≈ {np.hypot(q0, jit):.1f} ps (now {np.sqrt(np.mean(sj[:,1]**2)):.1f} ps)")

fig, ax = plt.subplots(figsize=(8, 3.5))
bins = np.arange(-150, 151, 5)
ax.hist(phi20, bins=bins, density=True, histtype="step", lw=1.5, label="measured at 20 ns")
x = np.linspace(-150, 150, 301); s20 = phi20.std()
ax.plot(x, np.exp(-x**2 / (2 * s20**2)) / (s20 * np.sqrt(2 * np.pi)), "k--", lw=1, label=f"Gaussian σ = {s20:.1f} ps")
ax.set_xlabel("single-shot deviation (ps)"); ax.set_ylabel("density"); ax.grid(alpha=0.3); ax.legend()
ax.set_title("single-shot spread at 20 ns (pulse pair)")
plt.tight_layout(); plt.show()

# %%
set_steps(0)
regs.write(CTRL, 0)      # back to normal mode (inputs from start_in / stop_in pins)
