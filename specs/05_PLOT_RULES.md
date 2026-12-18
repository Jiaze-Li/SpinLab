# Plot (Scientific Figure) Rules

Status: active
Scope: every scientific figure SpinLab renders — Cartesian XY, DualAxis, Heatmap (AFM, RSM) — in the live preview, PNG and PDF.
Sibling of `04_UI_RULES.md`, which governs app chrome. This file governs what is drawn *inside rendered figures*: text style, axis labels and display units. It does not change the UI font system. How the code implements the labels and units: [`PLOT_DISPLAY_SPEC.md`](../docs/architecture/workbench/PLOT_DISPLAY_SPEC.md).


Controls (not figure text) composition and layout: see `06_WORKBENCH_CONTROLS_UI.md`; this file does not define controls.

---

## Text Style

- `[HARD][must]` **Arial only.** All figure text — title, axis titles, tick labels, legend, colorbar labels, scale bar, data/point labels, math annotations (sub/superscripts, Greek letters) — uses the Arial family. Regular, Bold and Italic may coexist.
- `[HARD][must]` **Pure black or pure white only.** Text color is opaque `#000000` or `#FFFFFF`. No gray, no series/curve color, no translucent text. Anti-aliasing fringe pixels do not count as a violation.
- `[HARD][must]` **No text stroke, no text shadow.**
- `[HARD][must]` Text outside the plot area is black by default. The in-figure AFM scale bar keeps its black/white choice (white default).
- Font size stays user-adjustable through the existing controls. This spec sets no global size cap.
- Curves, markers, colorbar gradients, axis lines, scale-bar bar and auxiliary grid lines are **not** text and keep their own colors.
- Preview, PNG and PDF share the same text style; no render path may style text on its own.

## Layout

- Chart title is not bold.
- Axis titles are centered on the plot drawing area, not the full image.
- Font sizes are shared global plot defaults, not workflow physics.
- Tick targets are approximate targets, not guaranteed exact counts.

## Axis Labels and Units

- `[HARD][must]` A default label comes from the quantity's physical identity plus display policy, never invented per call site and never chosen by unit alone. Two quantities that share a unit keep separate labels.
- `[HARD][must]` A label states the unit of a number that is already converted; choosing a label never converts a value. Every scale factor is applied to the values and tested together with its label.
- `[HARD][must]` Display labels are never used as stored data keys. The AHE stored metric names `"Hc"` and `"R_AHE"` stay exactly as they are and are never derived from display labels.
- Labels may carry `math:` markup (`_{…}` subscript, `^{…}` superscript). Every render path draws the markup; the `math:` prefix and raw braces never appear in a figure.

| Quantity | Where | Label | Display unit / factor from stored value |
|---|---|---|---|
| External magnetic field | 3ω field sweep | `μ₀H (T)` | T (stored in T) |
| Coercive field | 3ω Hc vs T | `μ₀Hc (mT)` | mT (T × 1e3) |
| Device angle | 3ω RAHE vs device angle | `Ψ (deg)` | deg |
| Angle offset | XY Rotation | `φ (deg)` | deg |
| Scaling Law x | 3ω Scaling Law | `σ_{xx}^{2} × 10^{7} (S² cm⁻²)` | × 1e-11 from (S/m)² |
| Scaling Law y | 3ω Scaling Law | `E_{AHE}^{3ω} / (E_{xx}^{3}·σ_{xx}) × 10^{2} (Ω·μm³·V⁻²)` | values × 1e20; fit slope × 1e31, intercept × 1e20 |
| Temperature Dependence left | 3ω Temperature Dependence | `E_AHE^{3ω} / E_xx^3 × 10² (μm² V⁻²)` | × 1e14 from m² V⁻² |
| Temperature Dependence right | 3ω Temperature Dependence | `σxx × 10³ (S cm⁻¹)` | × 1e-5 from S/m |

- Magnetic field units are fixed per quantity (field in T, coercive field in mT); there is no magnitude-based T/mT switch.
- Scaling Law and Temperature Dependence follow literature conventions and are excluded from the generic labels. The Temperature Dependence left quantity `E_AHE³ω / E_xx³` is a different ratio from the Scaling Law y quantity `E_AHE³ω / (E_xx³·σxx)` and is never merged with it.
- The AHE field axis keeps its current label `H (T)` until its label is separated from the AHE axis lookup key.
- A label the user typed always wins over the default. A plot with no typed label shows the current default label, also when restored from an older Pack. Changing a default label never rewrites a stored Pack, key or user label.

## Compatibility

- Old Packs and user settings that carry a non-Arial `plotFontName` / `plotBoldFontName` (e.g. Times New Roman) must still decode. They are resolved to Arial at render time; the stored value is never a reason to emit a non-Arial face.
- Old Packs or code that request a colored/gray text color are resolved to black (white only when white is requested).

## Single Entry Points

| Concern | Entry point | Location |
|---|---|---|
| Font family + text color resolution, shared text line factory | `PlotTextPolicy` | `Sources/SpinLabApp/Workbench/Plot/PlotTextPolicy.swift` |
| Per-figure style carrier (sizes, font slots, transparent bg) | `WorkbenchChartStyle` (`makeTextLine`, `ctFont`) | `Sources/SpinLabApp/Workbench/Plot/WorkbenchChartStyle.swift` |
| Math markup (sub/superscript, Greek) | `MathMarkupRenderer` — uses `PlotTextPolicy` | `Sources/SpinLabApp/Workbench/Plot/MathMarkupRenderer.swift` |

Rules for code:

- Plot text code must not call `CTFontCreateWithName` / `CTFontCreate*` / `NSFont` / `UIFont` directly; use `PlotTextPolicy.font` or `WorkbenchChartStyle.makeTextLine`.
- Plot text code must not set `kCTStrokeColorAttributeName`, `kCTStrokeWidthAttributeName`, `setShadow`, or `setTextDrawingMode` to a stroke mode.
- Text color arguments must be `PlotTextPolicy.black` / `PlotTextPolicy.white` (the policy also snaps any other value defensively).

## Enforcement

1. **Plot Style Guard** — `scripts/check_plot_style.sh` scans plot renderer sources for the code rules above. Self-test with a deliberately violating fixture: `scripts/test_plot_style_guard.sh`.
   There is no inline exemption (a `plot-style:allow` comment is ignored and has its own rejecting fixture); the only exempt files are the two owner files, `PlotTextPolicy` and `MathMarkupRenderer`, fixed inside the script.
2. **Behavior tests** — `Tests/SpinLabAppTests/PlotStyleRulesTests.swift` renders real XY, DualAxis and Heatmap output and inspects fonts and pixels (PNG and PDF).
3. **CI** — `.github/workflows/plot-style-guard.yml` runs the guard on every pull request. Making it a *required* status check is a repository-admin setting (Branch protection / ruleset → require check `Plot Style Guard`); the workflow file alone does not enforce merging.
