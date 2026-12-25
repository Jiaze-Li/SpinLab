# 05 · SpinLab Plot Standard v1.0

> **Purpose**: Single authoritative visual and engineering standard for all SpinLab desktop, Web Library, and Research Brief figures (Refs #918, #910, #666).  
> **Structure**: **Part 1** is for human visual sign-off (reference figures). **Part 2** is the normative machine specification for AI / Coding Agents implementing SwiftUI, HTML/Canvas, or Python (`matplotlib`) renderers.  
> **Note**: Existing `specs/05_PLOT_RULES.md` is intentionally left untouched so follow-up PRs can merge without breaking `check_plot_style.sh` baselines.

---

## Part 1 · Human Visual Reference（给人看的标准样图）

Run `python3 specs/assets/generate_plot_standards.py` to generate both 300 dpi reference figures locally into `specs/assets/`:

- **1ω / 2ω / 3ω Harmonic Hall Standard**: `![SpinLab 3ω Standard](assets/spinlab_standard_threeomega.png)`
- **Core Transport Gallery (AHE · R–T · MR · XY Rotation · I–V)**: `![SpinLab Transport Standard](assets/spinlab_standard_transport_gallery.png)`

### Quick Visual Checklist
1. **Clean publication frame**: Four-sided closed box, inward major & minor ticks on all four sides, zero background gridlines (only subtle dashed zero-axes at `H = 0` or `y = 0`).
2. **No machine noise**: No long concatenated titles (`PN139 - o STO(110) 0° 30 K SR830-8 X`) and no raw hardware channel names (`sr830_8_x_v`) printed on the plot.
3. **Explicit line vs. marker-line semantics**: Continuous temperature/field sweeps use clean solid lines; sparse step sweeps (`3ω`) and extracted summary curves use **hollow markers + thin connecting lines**; fitted plots separate **hollow scatter data** from **solid/dashed fit lines**.

---

## Part 2 · Machine / Coding Agent Specification（给 AI 的严格规范）

### 2.1 Global Styling Tokens (Mandatory across all renderers)

| Token | Value | Notes |
| :--- | :--- | :--- |
| `font.family` | `Helvetica, Arial, DejaVu Sans` | Sans-serif only; italic math symbols, upright units |
| `font.axis_label` | `11.5–12 pt` | e.g., `$\mu_0 H\ (\mathrm{T})$`, `$\Delta V_X^{2\omega}\ (\mu\mathrm{V})$` |
| `font.tick_label` | `9.5–10 pt` | Tabular alignment; never round half-steps inaccurately |
| `frame.border` | `1.1 pt`, `#111827` | Closed 4-sided box (`top=True, right=True`) |
| `ticks.direction` | `in` (all 4 sides) | Major `4.5 pt` (`1.0 pt` wide), minor `2.3 pt` (`0.7 pt` wide) |
| `grid.enabled` | `false` | Never draw background Cartesian grids |
| `zero_line` | `#D1D5DB`, `--`, `0.8 pt` | Allowed only at physical zero (`H = 0`, `y = 0`) |
| `export.dpi` | `300 dpi` (PNG) / Vector (SVG, PDF) | Single-column `3.37 in`, double-column `7.0 in` |

### 2.2 Fixed Semantic Color Palette

- **Reference angle `0°` (locked)**: `#1F2937` (graphite black)
- **Discrete angles / series (in order)**: `#2563EB` (blue), `#DC2626` (red), `#059669` (green), `#D97706` (amber), `#7C3AED` (purple)
- **Single-loop sweep direction**: Up-sweep `#DC2626` (red), Down-sweep `#2563EB` (blue)
- **Multi-temperature sequential gradient (cold → warm)**: `#1E3A8A` → `#2563EB` → `#0891B2` → `#059669` → `#EA580C` → `#B91C1C`
- **Polar sign encoding**: Positive `+` = filled `#DC2626` (`●`), Negative `−` = hollow white fill with `#2563EB` stroke (`○`)
- **Forbidden**: Default Matplotlib blue `#1f77b4`

### 2.3 Explicit Line vs. Marker-Line Matrix (Per Measurement Type)

Never guess whether to draw markers. Follow this explicit per-type rule:

| Measurement Type | Default Primitive | Exact Rule |
| :--- | :--- | :--- |
| **1a. AHE — Field-sweep loops** | **Solid line** (dense) / **Hollow-marker line** (sparse) | `points_per_branch > 80` → solid line (`lw=1.6`); `points_per_branch <= 80` → hollow-marker line |
| **1b. AHE — R_AHE(T), H_c(T) summary** | **Always hollow-marker line** | Discrete extracted temperatures must always show markers |
| **2. R–T (incl. dR/dT inset)** | **Always pure solid line** | Continuous T-sweep; never draw circular markers on R–T or dR/dT |
| **3. MR** | **Pure solid line** (default) | Continuous H-sweep uses solid line; switch to hollow-marker line only if ultra-sparse (`<= 40` pts/branch) |
| **4. XY Rotation (AMR / PHE)** | **Depends on fit overlay** | **No fit**: `> 80` pts → solid line, `<= 80` pts → hollow-marker line. **With fit**: data = **hollow scatter (no connecting line)**, fit = **solid/dashed line** |
| **5a. 1ω / 2ω / 3ω — Field-sweep loops** | **Hollow-marker line** (default) | Lock-in step sweeps (`<= 80` pts/branch) use hollow-marker line to expose sampling & spikes; switch to solid line if `> 80` pts/branch |
| **5b. 1ω / 2ω / 3ω — Polar \|ΔR(θ)\|** | **Always pure scatter (no line)** | Filled red `+` / hollow blue `−`; **never connect or interpolate** |
| **6. I–V** | **Always hollow scatter + solid fit** | Experimental points unlinked; linear fit in `#DC2626` solid line |
| **7. RSM / AFM** | **2D colormap** | Line/marker rules not applicable |

**Primitive exact parameters**:
- **Pure solid line**: `lw = 1.6 pt`, `marker = None`
- **Hollow-marker line**: `lw = 1.05–1.25 pt`, `marker = "o"`, `ms = 3.8–4.2 pt`, `markerfacecolor = "white"`, `markeredgewidth = 1.0 pt`
- **Hollow scatter (fit comparison)**: `linestyle = "none"`, `marker = "o"`, `s = 34`, `facecolor = "white"`, `linewidth = 1.3 pt`
- **Fit / model curve**: `lw = 1.2–1.6 pt` (solid or `--`), `marker = None`

### 2.4 Per-Measurement Single Default Layout

1. **AHE (`AHE`)**
   - **Layout**: Multi-temperature **Y-offset vertical stack** sharing a single μ₀H axis; single-temperature single panel.
   - **Required**: `H = 0` dashed line; direct temperature labels on the left of each curve (no legend box); red/blue sweep-direction encoding + arrows on single-loop views; companion R_AHE(T) and H_c(T) summary plots.
2. **R–T (`RT`)**
   - **Layout**: **Direct overlay (no vertical stack)** preserving true ρ or R values for RRR comparison.
   - **Required**: Bottom-right inset plotting dR/dT (or dρ/dT) vs T with vertical dotted marker at T_c.
3. **MR (`MR`)**
   - **Layout**: **Normalized percentage overlay**, `MR = (R(H) - R(0)) / R(0) × 100%`, aligned at `(0, 0)`.
   - **Required**: Cold-to-warm temperature gradient with direct temperature labels or trend arrow.
4. **XY Rotation (`XYRotation`)**
   - **Layout**: **Side-by-side 2-panel** — Left: `AMR (%)`, Right: `PHE` (R_xy or ρ_xy).
   - **Required**: Fixed x-axis `0°–360°` (major ticks every `90°`); multi-T or multi-H overlay with cold-to-warm gradient; black dashed trigonometric fit line (cos²φ / sinφ cosφ).
5. **1ω / 2ω / 3ω Harmonic Hall (`ThreeOmega`)**
   - **Layout**: **Top row**: `1ω | 2ω | 3ω` side-by-side sharing identical μ₀H limits. **Bottom row** (rendered when ≥ 3 distinct device directions exist at the same temperature & current): **Polar plot** of `|ΔR^(nω)|`.
   - **Data rules**:
     - Overlay all device angles at the same `(temperature, current)` per harmonic; **never overlay different currents**.
     - Center each loop on zero vertically for display (`y - 0.5*(y_high+ + y_high-)`), **never normalize amplitude**.
     - Default to **X channel only**; keep **Y channel** collapsed behind a "Phase Diagnostics" toggle so Y flips are never mistaken for AHE.
     - Polar plot: filled `#DC2626` for `+`, hollow `#2563EB` for `−`, **never interpolate between angles**.
     - Multi-temperature expansion: stack rows vertically by temperature (one `1ω | 2ω | 3ω` row per temperature).
6. **I–V (`IV`)**
   - **Layout**: Single panel with hollow scatter points + `#DC2626` solid linear fit.
   - **Required**: Corner summary badge showing fitted `R` and `R²`.
7. **RSM / AFM (`RSM`, `AFM`)**
   - **Layout**: Single 2D map with zero outer machine titles.
   - **Required**: RSM uses log-intensity `viridis` with compact right colorbar; AFM uses `afmhot` with bottom-left physical scale bar.

### 2.5 Hard Prohibitions & Automated Guardrails (`check_plot_style.sh`)

- **No machine titles or raw channel strings** (`sr830_*`, raw filenames) inside figure canvas.
- **No legend occluding data**: place shared legends horizontally above the axes or use direct curve labels.
- **No silent dropping or guessing**: missing harmonics, missing `0°`, or failed fits must render an explicit neutral placeholder card with reason.
- **Reference Matplotlib `rcParams`**:

```python
SPINLAB_RC = {
    "font.family": "sans-serif",
    "font.sans-serif": ["Helvetica", "Arial", "DejaVu Sans"],
    "mathtext.fontset": "dejavusans",
    "font.size": 10.5,
    "axes.labelsize": 11.2,
    "xtick.labelsize": 9.6,
    "ytick.labelsize": 9.6,
    "axes.linewidth": 1.1,
    "axes.edgecolor": "#111827",
    "xtick.direction": "in",
    "ytick.direction": "in",
    "xtick.top": True,
    "ytick.right": True,
    "xtick.major.size": 4.5,
    "ytick.major.size": 4.5,
    "xtick.minor.size": 2.3,
    "ytick.minor.size": 2.3,
    "axes.grid": False,
    "savefig.dpi": 300,
}
```
