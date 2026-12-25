#!/usr/bin/env python3
"""Render SpinLab Plot Standard v1.0 reference figures into specs/assets/."""

from pathlib import Path
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.gridspec as gridspec
from matplotlib.ticker import AutoMinorLocator, MultipleLocator

OUT_DIR = Path(__file__).resolve().parent

plt.rcParams.update({
    "font.family": "sans-serif",
    "font.sans-serif": ["Helvetica", "Arial", "DejaVu Sans"],
    "mathtext.fontset": "dejavusans",
    "font.size": 10.5,
    "axes.labelsize": 11.2,
    "axes.titlesize": 11.0,
    "xtick.labelsize": 9.6,
    "ytick.labelsize": 9.6,
    "axes.linewidth": 1.1,
    "axes.edgecolor": "#111827",
    "xtick.color": "#111827",
    "ytick.color": "#111827",
    "xtick.direction": "in",
    "ytick.direction": "in",
    "xtick.top": True,
    "ytick.right": True,
    "xtick.major.width": 1.0,
    "ytick.major.width": 1.0,
    "xtick.minor.width": 0.7,
    "ytick.minor.width": 0.7,
    "xtick.major.size": 4.5,
    "ytick.major.size": 4.5,
    "xtick.minor.size": 2.3,
    "ytick.minor.size": 2.3,
    "axes.grid": False,
    "figure.facecolor": "white",
    "axes.facecolor": "white",
    "savefig.dpi": 300,
    "savefig.bbox": "tight",
    "savefig.pad_inches": 0.16,
})

C_REF = "#1F2937"
C_BLUE = "#2563EB"
C_RED = "#DC2626"
C_GREEN = "#059669"
C_ZERO = "#D1D5DB"
TEMP_COLORS = ["#1E3A8A", "#2563EB", "#0891B2", "#059669", "#EA580C", "#B91C1C"]


def style_axes(ax, zero_x=False, zero_y=False, minor_x=2, minor_y=2):
    ax.xaxis.set_minor_locator(AutoMinorLocator(minor_x))
    ax.yaxis.set_minor_locator(AutoMinorLocator(minor_y))
    if zero_x:
        ax.axvline(0, color=C_ZERO, ls="--", lw=0.8, zorder=0)
    if zero_y:
        ax.axhline(0, color=C_ZERO, ls="--", lw=0.8, zorder=0)


def hysteresis_loop(H_up, H_down, amp, Hc, slope=0.0, width=0.08, noise=0.0, seed=0):
    rng = np.random.default_rng(seed)
    y_up = amp * np.tanh((H_up - Hc) / width) + slope * H_up
    y_dn = amp * np.tanh((H_down + Hc) / width) + slope * H_down
    if noise > 0:
        y_up += rng.normal(0, noise, size=H_up.size)
        y_dn += rng.normal(0, noise, size=H_down.size)
    return y_up, y_dn


def render_threeomega():
    fig = plt.figure(figsize=(11.4, 7.2))
    gs = gridspec.GridSpec(2, 3, height_ratios=[1.2, 1.0], hspace=0.52, wspace=0.30)

    H_up = np.linspace(-1.2, 1.2, 29)
    H_dn = np.linspace(1.2, -1.2, 29)
    angles = [0, 30, 60, 90]
    angle_colors = {0: C_REF, 30: C_BLUE, 60: C_RED, 90: C_GREEN}

    harmonics = [
        ("1ω  (X channel · sparse)", r"$\Delta V_X^{1\omega}\ (\mu\mathrm{V})$",
         {0: 210, 30: 205, 60: 214, 90: 208}, 2.2, 0.35, (-260, 260)),
        ("2ω  (X channel · sparse)", r"$\Delta V_X^{2\omega}\ (\mu\mathrm{V})$",
         {0: 1.85, 30: 1.55, 60: 0.90, 90: -0.15}, 0.04, 0.35, (-2.3, 2.3)),
        ("3ω  (X channel · sparse)", r"$\Delta V_X^{3\omega}\ (\mu\mathrm{V})$",
         {0: 0.72, 30: 0.38, 60: -0.32, 90: -0.68}, 0.022, 0.35, (-0.95, 0.95)),
    ]

    for col, (title, ylabel, amps, noise_lvl, Hc, ylim) in enumerate(harmonics):
        ax = fig.add_subplot(gs[0, col])
        style_axes(ax, zero_x=True, zero_y=True)
        for idx, ang in enumerate(angles):
            y_up, y_dn = hysteresis_loop(
                H_up, H_dn, amps[ang], Hc=Hc, width=0.14,
                noise=noise_lvl, seed=10 * col + idx
            )
            center = 0.5 * (np.mean(y_up[:4]) + np.mean(y_up[-4:]))
            c = angle_colors[ang]
            lw = 1.25 if ang == 0 else 1.05
            ms = 4.2 if ang == 0 else 3.7
            mew = 1.15 if ang == 0 else 0.95
            z = 5 if ang == 0 else 3
            ax.plot(H_up, y_up - center, color=c, lw=lw, marker="o", ms=ms,
                    mfc="white", mec=c, mew=mew, zorder=z, label=f"{ang}°")
            ax.plot(H_dn, y_dn - center, color=c, lw=lw, marker="o", ms=ms,
                    mfc="white", mec=c, mew=mew, zorder=z)
        ax.set_xlim(-1.28, 1.28)
        ax.set_ylim(*ylim)
        ax.xaxis.set_major_locator(MultipleLocator(0.5))
        ax.set_xlabel(r"$\mu_0 H\ (\mathrm{T})$")
        ax.set_ylabel(ylabel)
        ax.set_title(title, loc="left", pad=7, fontweight="bold", color="#111827")
        if col == 0:
            ax.text(0.05, 0.93, "30 K · 0.5 mA\n29 pts/branch", transform=ax.transAxes,
                    fontsize=8.6, color="#4B5563", ha="left", va="top")
        if col == 1:
            ax.legend(loc="upper center", bbox_to_anchor=(0.5, 1.25), ncol=4,
                      frameon=False, handlelength=1.8, columnspacing=1.3, fontsize=10)

    polar_rad = np.deg2rad(np.arange(0, 360, 30))
    polar_specs = [
        (0.42 + 0.015 * np.cos(2 * polar_rad), 0.55, [0.2, 0.4], r"$|\Delta R^{1\omega}|\ (\Omega)$"),
        (3.7 * np.cos(polar_rad), 4.5, [2, 4], r"$|\Delta R^{2\omega}|\ (\mathrm{m}\Omega)$"),
        (1.45 * np.cos(2 * polar_rad), 1.8, [0.8, 1.6], r"$|\Delta R^{3\omega}|\ (\mathrm{m}\Omega)$"),
    ]

    for col, (vals, rmax, rticks, unit_lbl) in enumerate(polar_specs):
        axp = fig.add_subplot(gs[1, col], projection="polar")
        axp.set_theta_zero_location("E")
        axp.set_theta_direction(1)
        axp.set_rlim(0, rmax)
        axp.set_rticks(rticks)
        axp.set_rlabel_position(67.5)
        axp.tick_params(axis="y", labelsize=8.2, colors="#6B7280")
        axp.tick_params(axis="x", labelsize=8.8, colors="#374151", pad=3)
        axp.set_xticks(np.deg2rad([0, 90, 180, 270]))
        axp.set_xticklabels(["0°\n[001]", "90°\n[1$\\bar{1}$0]", "180°", "270°"])
        axp.grid(color="#E5E7EB", lw=0.75)
        axp.spines["polar"].set_color("#9CA3AF")
        axp.spines["polar"].set_linewidth(0.9)

        pos, neg = vals >= 0, vals < 0
        if np.any(pos):
            axp.scatter(polar_rad[pos], np.abs(vals[pos]), s=46, facecolor=C_RED,
                        edgecolor=C_RED, linewidth=1.3, zorder=4, label="+ (filled)")
        if np.any(neg):
            axp.scatter(polar_rad[neg], np.abs(vals[neg]), s=46, facecolor="white",
                        edgecolor=C_BLUE, linewidth=1.5, zorder=4, label="− (hollow)")
        axp.set_title(unit_lbl, fontsize=10.2, pad=18, color="#111827", fontweight="bold")
        if col == 2:
            axp.legend(loc="lower right", bbox_to_anchor=(1.36, -0.14),
                       frameon=False, fontsize=8.8, handletextpad=0.3)

    fig.suptitle("SpinLab Standard — 5. 1ω / 2ω / 3ω Harmonic Hall (Hollow-Marker Sweep + Polar |ΔR|)",
                 fontsize=12.2, fontweight="bold", y=1.01, color="#111827")
    fig.savefig(OUT_DIR / "spinlab_standard_threeomega.png")
    plt.close(fig)


def render_transport_gallery():
    fig2 = plt.figure(figsize=(12.8, 8.0))
    gs2 = gridspec.GridSpec(2, 3, hspace=0.40, wspace=0.28)

    # 1. AHE Y-stack
    ax1 = fig2.add_subplot(gs2[0, 0])
    style_axes(ax1, zero_x=True)
    H_u, H_d = np.linspace(-2.0, 2.0, 200), np.linspace(2.0, -2.0, 200)
    temps_ahe = [10, 40, 80, 110, 130, 145]
    amps_ahe = [-0.40, -0.34, -0.20, 0.14, 0.26, 0.15]
    hcs_ahe = [0.68, 0.52, 0.34, 0.22, 0.12, 0.04]
    offsets = np.arange(len(temps_ahe)) * 1.15
    for i, (T, amp, hc, off) in enumerate(zip(temps_ahe, amps_ahe, hcs_ahe, offsets)):
        yu, yd = hysteresis_loop(H_u, H_d, amp, Hc=hc, slope=-0.015, width=0.07)
        col = TEMP_COLORS[i]
        ax1.plot(H_u, yu + off, color=col, lw=1.6)
        ax1.plot(H_d, yd + off, color=col, lw=1.6)
        ax1.text(-1.92, yu[0] + off + 0.10, f"{T} K", fontsize=8.5, color=col, fontweight="bold", va="bottom")
    ax1.annotate("", xy=(0.55, offsets[0] - 0.56), xytext=(-0.35, offsets[0] - 0.56),
                 arrowprops=dict(arrowstyle="->", color=C_RED, lw=1.25))
    ax1.annotate("", xy=(-0.55, offsets[0] + 0.56), xytext=(0.35, offsets[0] + 0.56),
                 arrowprops=dict(arrowstyle="->", color=C_BLUE, lw=1.25))
    ax1.set_xlim(-2.05, 2.05)
    ax1.set_ylim(-0.88, offsets[-1] + 0.78)
    ax1.set_xlabel(r"$\mu_0 H\ (\mathrm{T})$")
    ax1.set_ylabel(r"$\rho_{xy}\ (\mu\Omega\cdot\mathrm{cm},\ \mathrm{offset})$")
    ax1.set_title("1. AHE  (Y-stack)", loc="left", pad=7, fontweight="bold")

    # 2. R-T Overlay + dρ/dT inset
    ax2 = fig2.add_subplot(gs2[0, 1])
    style_axes(ax2)
    T_rt = np.linspace(5, 300, 300)
    rho_110 = 42 + 0.48 * T_rt + 22 * np.tanh((T_rt - 148) / 14.0) + 22 - 0.12 * np.maximum(0, T_rt - 148)
    rho_001 = 28 + 0.44 * T_rt + 20 * np.tanh((T_rt - 150) / 14.0) + 20 - 0.11 * np.maximum(0, T_rt - 150)
    ax2.plot(T_rt, rho_110, color=C_REF, lw=1.7, label=r"$I \parallel [1\bar{1}0]$")
    ax2.plot(T_rt, rho_001, color=C_RED, lw=1.6, ls="--", label=r"$I \parallel [001]$")
    ax2.set_xlim(0, 305)
    ax2.set_ylim(20, 235)
    ax2.set_xlabel(r"$T\ (\mathrm{K})$")
    ax2.set_ylabel(r"$\rho_{xx}\ (\mu\Omega\cdot\mathrm{cm})$")
    ax2.legend(loc="upper left", frameon=False, fontsize=9.2)
    ax2.set_title("2. R–T  (Overlay + Inset)", loc="left", pad=7, fontweight="bold")
    ax2_in = ax2.inset_axes([0.52, 0.15, 0.43, 0.38])
    ax2_in.set_facecolor("white")
    drho = np.gradient(rho_110, T_rt)
    ax2_in.plot(T_rt, drho, color=C_REF, lw=1.3)
    ax2_in.axvline(148, color=C_RED, ls=":", lw=1.0)
    ax2_in.text(156, np.max(drho) * 0.85, r"$T_c$", color=C_RED, fontsize=8.8, fontweight="bold")
    ax2_in.set_xlabel(r"$T\ (\mathrm{K})$", fontsize=8.2, labelpad=1)
    ax2_in.set_ylabel(r"$\mathrm{d}\rho/\mathrm{d}T$", fontsize=8.2, labelpad=1)
    ax2_in.tick_params(labelsize=7.6, direction="in", top=True, right=True)
    ax2_in.set_xlim(0, 300)

    # 3. MR % Overlay
    ax3 = fig2.add_subplot(gs2[0, 2])
    style_axes(ax3, zero_x=True, zero_y=True)
    H_mr = np.linspace(-7, 7, 240)
    for i, sc in enumerate([-18.5, -13.0, -8.5, -4.8, -2.2]):
        ax3.plot(H_mr, sc * (1 - np.exp(-(np.abs(H_mr) / 2.6)**1.35)), color=TEMP_COLORS[i], lw=1.65)
    ax3.annotate("", xy=(4.4, -2.6), xytext=(4.4, -15.8),
                 arrowprops=dict(arrowstyle="->", color="#374151", lw=1.25))
    ax3.text(4.75, -15.8, "10 K", fontsize=8.6, color=TEMP_COLORS[0], fontweight="bold", va="center")
    ax3.text(4.75, -2.6, "140 K", fontsize=8.6, color=TEMP_COLORS[4], fontweight="bold", va="center")
    ax3.set_xlim(-7.2, 7.2)
    ax3.set_ylim(-21, 2.2)
    ax3.set_xlabel(r"$\mu_0 H\ (\mathrm{T})$")
    ax3.set_ylabel(r"$\mathrm{MR} = \Delta R/R(0)\ (\%)$")
    ax3.set_title("3. MR  (% Overlay)", loc="left", pad=7, fontweight="bold")

    # 4. XY Rotation AMR & PHE
    gs_xy = gridspec.GridSpecFromSubplotSpec(1, 2, subplot_spec=gs2[1, 0:2], wspace=0.26)
    phi = np.linspace(0, 360, 181)
    phi_rad = np.deg2rad(phi)
    fields_xy = [1, 3, 5, 7, 9]

    ax4a = fig2.add_subplot(gs_xy[0, 0])
    style_axes(ax4a, zero_y=True)
    for i, B in enumerate(fields_xy):
        ax4a.plot(phi, -8.0 * (B / 9.0)**1.2 * np.sin(phi_rad)**2, color=TEMP_COLORS[i], lw=1.6, label=f"{B} T")
    ax4a.plot(phi, -8.0 * np.sin(phi_rad)**2, color="#111827", ls="--", lw=1.1, label="Fit")
    ax4a.set_xlim(0, 360)
    ax4a.set_ylim(-10.2, 0.8)
    ax4a.xaxis.set_major_locator(MultipleLocator(90))
    ax4a.set_xlabel(r"$\varphi\ (^\circ)$")
    ax4a.set_ylabel(r"$\mathrm{AMR}\ (\%)$")
    ax4a.legend(loc="lower center", ncol=3, frameon=False, fontsize=8.2, handlelength=1.3, columnspacing=0.9)
    ax4a.set_title("4a. XY Rotation — AMR", loc="left", pad=7, fontweight="bold")

    ax4b = fig2.add_subplot(gs_xy[0, 1])
    style_axes(ax4b, zero_y=True)
    for i, B in enumerate(fields_xy):
        ax4b.plot(phi, 4.2 * (B / 9.0)**1.25 * np.sin(phi_rad) * np.cos(phi_rad), color=TEMP_COLORS[i], lw=1.6)
    ax4b.plot(phi, 4.2 * np.sin(phi_rad) * np.cos(phi_rad), color="#111827", ls="--", lw=1.1)
    ax4b.set_xlim(0, 360)
    ax4b.set_ylim(-2.65, 2.55)
    ax4b.xaxis.set_major_locator(MultipleLocator(90))
    ax4b.set_xlabel(r"$\varphi\ (^\circ)$")
    ax4b.set_ylabel(r"$\rho_{xy}^{\mathrm{PHE}}\ (\mu\Omega\cdot\mathrm{cm})$")
    ax4b.set_title("4b. XY Rotation — PHE", loc="left", pad=7, fontweight="bold")
    ax4b.text(0.96, 0.05, "10 K · $\\sin\\varphi\\cos\\varphi$ fit", transform=ax4b.transAxes,
              fontsize=8.5, color="#4B5563", ha="right", va="bottom")

    # 6. I-V
    ax6 = fig2.add_subplot(gs2[1, 2])
    style_axes(ax6, zero_x=True, zero_y=True)
    rng = np.random.default_rng(42)
    I_mA = np.linspace(-1.0, 1.0, 21)
    V_mV = 42.8 * I_mA + rng.normal(0, 0.45, size=I_mA.size)
    slope, intercept = np.polyfit(I_mA, V_mV, 1)
    V_fit = slope * I_mA + intercept
    r2 = 1 - np.sum((V_mV - V_fit)**2) / np.sum((V_mV - np.mean(V_mV))**2)
    ax6.plot(I_mA, V_fit, color=C_RED, lw=1.6, zorder=2)
    ax6.scatter(I_mA, V_mV, s=34, facecolor="white", edgecolor=C_REF, linewidth=1.3, zorder=3)
    ax6.set_xlim(-1.12, 1.12)
    ax6.set_xlabel(r"$I\ (\mathrm{mA})$")
    ax6.set_ylabel(r"$V\ (\mathrm{mV})$")
    ax6.set_title("6. I–V  (Ohmic Check)", loc="left", pad=7, fontweight="bold")
    ax6.text(0.95, 0.09, f"$R = {slope:.1f}\\ \\Omega$\n$R^2 = {r2:.5f}$",
             transform=ax6.transAxes, fontsize=9.2, color="#111827", ha="right", va="bottom",
             bbox=dict(boxstyle="round,pad=0.32", facecolor="#F9FAFB", edgecolor="#E5E7EB", lw=0.8))

    fig2.suptitle("SpinLab Standard — Core Transport Gallery (AHE · R–T · MR · XY Rotation · I–V)",
                  fontsize=12.5, fontweight="bold", y=0.99, color="#111827")
    fig2.savefig(OUT_DIR / "spinlab_standard_transport_gallery.png")
    plt.close(fig2)


if __name__ == "__main__":
    render_threeomega()
    render_transport_gallery()
    print("Generated SpinLab Plot Standard v1.0 figures in", OUT_DIR)
