#!/usr/bin/env python3
"""Draw the sample figure of specs/05_PLOT_RULES.md, "Combined figures", from synthetic data.

Usage: python3 specs/assets/generate_plot_standards.py   (needs numpy and matplotlib)
"""

from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
from matplotlib import font_manager
from matplotlib.colors import LinearSegmentedColormap
from matplotlib.ticker import AutoMinorLocator, MultipleLocator

OUT_DIR = Path(__file__).resolve().parent

# The rules ask for Arial. Liberation Sans has the same widths and stands in where Arial is not installed.
INSTALLED = {f.name for f in font_manager.fontManager.ttflist}
FONT = next((name for name in ("Arial", "Liberation Sans") if name in INSTALLED), "DejaVu Sans")

plt.rcParams.update({
    "font.family": FONT,
    "mathtext.fontset": "custom",
    "mathtext.rm": FONT,
    "mathtext.it": f"{FONT}:italic",
    "mathtext.bf": f"{FONT}:bold",
    "mathtext.cal": FONT,
    "font.size": 10.5,
    "axes.labelsize": 11.5,
    "xtick.labelsize": 9.5,
    "ytick.labelsize": 9.5,
    "axes.linewidth": 1.1,
    "text.color": "black",
    "axes.labelcolor": "black",
    "xtick.direction": "in",
    "ytick.direction": "in",
    "xtick.top": True,
    "ytick.right": True,
    "axes.grid": False,
    "savefig.dpi": 200,
    "savefig.bbox": "tight",
    "savefig.pad_inches": 0.12,
})

ZERO = dict(color="#9CA3AF", ls="--", lw=0.8, zorder=0)
LOOP = dict(ls="-", lw=1.5)
HOLLOW = dict(marker="o", ms=4.8, mfc="white", mew=1.1)
STACK_GAP = 0.3
# The app's series colours (WorkbenchChartRenderer.seriesColors); the first is the 0° device.
SERIES = ["#1F77B4", "#FF7F0E", "#2CA02C", "#D62728"]
PLUS, MINUS = "#DC2626", "#2563EB"
TEMPERATURE = LinearSegmentedColormap.from_list(
    "cold_to_warm", ["#1E3A8A", "#2563EB", "#0891B2", "#059669", "#EA580C", "#B91C1C"])


def temperature_colors(temperatures):
    """One colour per temperature, evenly spaced from cold to warm by rank."""
    ordered = sorted(temperatures)
    return {t: TEMPERATURE(i / max(len(ordered) - 1, 1)) for i, t in enumerate(ordered)}


def stack_offsets(curves, gap=STACK_GAP):
    """SpinLab's gap rule, bottom to top: clear gap = gap x tallest peak-to-peak, the bottom curve is not moved."""
    lows, highs = [c.min() for c in curves], [c.max() for c in curves]
    clear = gap * max(h - l for l, h in zip(lows, highs))
    offsets = [0.0]
    for i in range(1, len(curves)):
        offsets.append(offsets[-1] + highs[i - 1] - lows[i] + clear)
    return offsets


def finish(ax, title=None):
    ax.xaxis.set_minor_locator(AutoMinorLocator(2))
    ax.yaxis.set_minor_locator(AutoMinorLocator(2))
    ax.tick_params(which="major", length=4.5, width=1.0)
    ax.tick_params(which="minor", length=2.4, width=0.7)
    if title:
        ax.set_title(title, loc="left", pad=6, fontsize=10.5)


def end_label(ax, x, y, text):
    """A black label above the right end of a curve."""
    ax.annotate(text, (x, y), xytext=(0, 2.5), textcoords="offset points", ha="right", va="bottom", fontsize=9)


def hall_loop(h, amplitude, hc, width):
    """Up and down sweep of a loop; a negative amplitude gives an inverted loop."""
    return amplitude * np.tanh((h - hc) / width), amplitude * np.tanh((h + hc) / width)


def butterfly(h, slope, hc):
    """Recorded resistance of a film whose two branches meet at zero field."""
    def branch(field):
        switched = 1 / (1 + np.exp(-(field - hc) / 0.03)) if hc > 0 else 0.5 * (1 + np.tanh(field / 0.35))
        return 100 + slope * field * (1 - 2 * switched)
    return branch(h), branch(-h)


def mr_percent(h, up, down):
    """MR = (R(H) - R(0)) / R(0); R(0) is the mean of the two branches at zero field."""
    r0 = 0.5 * (np.interp(0, h, up) + np.interp(0, h, down))
    return 100 * (up / r0 - 1), 100 * (down / r0 - 1)


def draw_stack(ax, h, loops):
    colors = temperature_colors(loops)
    offsets = stack_offsets([np.concatenate(pair) for pair in loops.values()])
    for (t, (up, down)), offset in zip(loops.items(), offsets):
        ax.plot(h, up + offset, color=colors[t], **LOOP)
        ax.plot(h, down + offset, color=colors[t], **LOOP)
        end = h > 0.72 * h[-1]
        end_label(ax, 0.93 * h[-1], max(up[end].max(), down[end].max()) + offset, f"{t} K")
    low, high = ax.get_ylim()
    ax.set_ylim(low, high + 0.05 * (high - low))  # room for the top label


def draw_ahe(ax):
    h = np.linspace(-2, 2, 401)
    temperatures = [10, 40, 80, 110, 130, 145, 160]
    loops = {t: tuple(y - 0.012 * h for y in hall_loop(h, a, hc, w)) for t, a, hc, w in zip(
        temperatures, [-0.40, -0.34, -0.20, 0.10, 0.24, 0.15, 0.05],
        [0.68, 0.52, 0.34, 0.22, 0.10, 0.03, 0.0], [0.07] * 5 + [0.15, 0.6])}
    ax.axvline(0, **ZERO)
    draw_stack(ax, h, loops)
    # Field up runs on the upper branch of an inverted loop, field down on the lower one.
    arrow = dict(arrowstyle="->", color="black", lw=1.2)
    ax.annotate("", xy=(0.45, 0.50), xytext=(-0.45, 0.50), arrowprops=arrow)
    ax.annotate("", xy=(-0.45, -0.50), xytext=(0.45, -0.50), arrowprops=arrow)
    ax.set_xlim(-2, 2)
    ax.set_ylim(bottom=-0.66)
    ax.set_xlabel("$μ_0H$ (T)")
    ax.set_ylabel("$R_{xy}$ (Ω)")


def draw_rt(ax):
    t, tc = np.linspace(5, 300, 591), 150.0
    slope = np.where(t < tc, 0.25 + 0.75 * (t / tc) ** 1.5, 0.42 + 0.35 * np.exp(-(t - tc) / 6))
    rise = np.concatenate([[0], np.cumsum(slope[1:] * np.diff(t))])
    curves = {"[1$\\bar{1}$0]": 62 + rise, "[001]": 40 + 0.9 * rise}
    inset = ax.inset_axes([0.58, 0.15, 0.36, 0.25])
    for (label, rho), color in zip(curves.items(), SERIES):
        ax.plot(t, rho, color=color, label=label, **LOOP)
        inset.plot(t, np.gradient(rho, t), color=color, lw=1.1)
    ax.set_xlim(0, 300)
    ax.set_ylim(0, 260)
    ax.set_xlabel("$T$ (K)")
    ax.set_ylabel("$ρ_{xx}$ (μΩ cm)")
    ax.legend(loc="upper left", frameon=False, handlelength=1.6)
    inset.axvline(tc, color="black", ls=":", lw=0.9)
    inset.text(tc + 8, 1.02, "$T_C$", fontsize=8.5, va="top")
    inset.set(xlim=(0, 300), ylim=(0, 1.15), xticks=[0, 150, 300], yticks=[0, 0.5, 1])
    inset.tick_params(labelsize=7.5, length=2.5)
    inset.set_xlabel("$T$ (K)", fontsize=8, labelpad=0)
    inset.set_ylabel("d$ρ$/d$T$", fontsize=8, labelpad=1)


def draw_mr(ax):
    h = np.linspace(-4, 4, 1601)
    loops = {t: mr_percent(h, *butterfly(h, slope, hc)) for t, slope, hc in zip(
        [5, 20, 40, 80, 120, 140, 160], [0.28, 0.33, 0.35, 0.40, 0.60, 0.75, 0.35], [1.5, 1.1, 0.75, 0.3, 0, 0, 0])}
    ax.axvline(0, **ZERO)
    draw_stack(ax, h, loops)
    ax.set_xlim(-4, 4)
    ax.set_xlabel("$μ_0H$ (T)")
    ax.set_ylabel("MR (%)")


def draw_rotation(top, bottom):
    phi, fine, scales = np.arange(0, 361, 15), np.linspace(0, 360, 721), {5: 4.0, 50: 2.6, 100: 1.2}
    colors, rng = temperature_colors(scales), np.random.default_rng(3)
    for ax, shape in ((top, lambda a: -np.sin(np.deg2rad(a)) ** 2),
                      (bottom, lambda a: np.sin(np.deg2rad(a)) * np.cos(np.deg2rad(a)))):
        fits = [scale * shape(fine) for scale in scales.values()]
        for (t, scale), fit, offset in zip(scales.items(), fits, stack_offsets(fits)):
            ax.plot(fine, fit + offset, color=colors[t], lw=1.3)
            ax.plot(phi, scale * shape(phi) + offset + rng.normal(0, 0.06, phi.size),
                    ls="none", color=colors[t], **HOLLOW)
            end_label(ax, 346, fit[-1] + offset + (0.25 if ax is top else 0.14 * scale + 0.25), f"{t} K")
        low, high = ax.get_ylim()
        ax.set_ylim(low, high + 0.14 * (high - low))
        ax.set_xlim(0, 360)
        ax.xaxis.set_major_locator(MultipleLocator(90))
    top.set_ylabel("AMR (%)")
    bottom.set_ylabel("$Δρ_{xy}/ρ_{xx}$ (%)")
    bottom.set_xlabel("$φ$ (deg)")
    top.tick_params(labelbottom=False)


def third_harmonic(angle):
    return 1.45 * np.cos(np.deg2rad(2 * angle))


def draw_harmonic_loops(ax):
    h, rng = np.linspace(-1.2, 1.2, 241), np.random.default_rng(2)
    ax.axvline(0, **ZERO)
    ax.axhline(0, **ZERO)
    for angle, color in zip((0, 30, 60, 90), SERIES):
        up, down = hall_loop(h, third_harmonic(angle), 0.35, 0.10)
        ax.plot(h, up + rng.normal(0, 0.02, h.size), color=color, label=f"{angle}°", **LOOP)
        ax.plot(h, down + rng.normal(0, 0.02, h.size), color=color, **LOOP)
    ax.set_xlim(-1.2, 1.2)
    ax.set_ylim(-1.7, 2.1)
    ax.set_xlabel("$μ_0H$ (T)")
    ax.set_ylabel("$R_{xy}^{3ω}$ (mΩ)")
    ax.legend(loc="upper center", ncol=4, frameon=False, handlelength=1.1, columnspacing=1.0, fontsize=9)


def draw_angle(signed, polar):
    psi, fine = np.arange(0, 360, 30), np.linspace(0, 360, 721)
    values, fit = third_harmonic(psi) + np.random.default_rng(5).normal(0, 0.05, psi.size), third_harmonic(fine)
    signed.axhline(0, **ZERO)
    signed.plot(fine, fit, color=PLUS, lw=1.3)
    signed.plot(psi, values, ls="none", color="black", **HOLLOW)
    signed.set_xlim(-10, 370)
    signed.xaxis.set_major_locator(MultipleLocator(90))
    signed.set_xlabel("Ψ (deg)")
    signed.set_ylabel("$R_{AHE}^{3ω}$ (mΩ)")
    for sign, color, face, label in ((1, PLUS, PLUS, "+"), (-1, MINUS, "white", "−")):
        polar.plot(np.deg2rad(fine), np.where(sign * fit >= 0, abs(fit), np.nan), color=color, lw=1.0)
        keep = sign * values > 0
        polar.plot(np.deg2rad(psi[keep]), abs(values[keep]), ls="none", marker="o", ms=5.5,
                   mfc=face, mec=color, mew=1.2, label=label)
    polar.set_rlim(0, 1.75)
    polar.set_rticks([0.5, 1, 1.5])
    polar.set_rlabel_position(45)
    polar.set_xticks(np.deg2rad([0, 90, 180, 270]))
    polar.tick_params(labelsize=8.5)
    polar.grid(color="#D1D5DB", lw=0.7)
    polar.legend(loc="lower left", bbox_to_anchor=(-0.2, -0.12), frameon=False, handletextpad=0.1)


def draw_iv(ax):
    current = np.linspace(-1, 1, 21)
    voltage = 42.8 * current + np.random.default_rng(42).normal(0, 0.6, current.size)
    ax.axhline(0, **ZERO)
    ax.axvline(0, **ZERO)
    ax.plot(current, np.polyval(np.polyfit(current, voltage, 1), current), color="black", ls="--", lw=1.2)
    ax.plot(current, voltage, ls="none", color=SERIES[0], **HOLLOW)
    ax.set_xlabel("$I$ (mA)")
    ax.set_ylabel("$V$ (mV)")


def main():
    fig = plt.figure(figsize=(16.4, 8.8))
    grid = fig.add_gridspec(2, 4, hspace=0.27, wspace=0.30)
    ahe, rt, mr = (fig.add_subplot(grid[0, i]) for i in range(3))
    pair = grid[0, 3].subgridspec(2, 1, hspace=0.0)
    amr, phe = fig.add_subplot(pair[0]), fig.add_subplot(pair[1])
    loops, signed = fig.add_subplot(grid[1, 0]), fig.add_subplot(grid[1, 1])
    polar, iv = fig.add_subplot(grid[1, 2], projection="polar"), fig.add_subplot(grid[1, 3])

    draw_ahe(ahe)
    draw_rt(rt)
    draw_mr(mr)
    draw_rotation(amr, phe)
    draw_harmonic_loops(loops)
    draw_angle(signed, polar)
    draw_iv(iv)
    for ax, title in ((ahe, "AHE"), (rt, "R–T"), (mr, "MR"), (amr, "XY rotation"), (phe, None),
                      (loops, "3ω loops, one temperature"), (signed, "3ω against device angle"), (iv, "I–V")):
        finish(ax, title)
    polar.set_title("3ω polar, optional", loc="left", pad=6, fontsize=10.5)
    fig.align_ylabels([amr, phe])
    fig.text(0.125, 0.03, "Synthetic data. Stacked curves are shifted vertically; the bottom one is at its true value.",
             fontsize=9)
    fig.savefig(OUT_DIR / "plot_standard.png")
    print("Drew", OUT_DIR / "plot_standard.png", "with", FONT)


if __name__ == "__main__":
    main()
