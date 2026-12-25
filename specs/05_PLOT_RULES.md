# Plot (Scientific Figure) Rules

Scope: every scientific figure SpinLab renders — Cartesian XY, DualAxis, Heatmap (AFM, RSM) — in the live preview, PNG and PDF. This file is the single source for what is drawn *inside rendered figures*: text style, axis labels and display units. App chrome is in [04_UI_RULES.md](04_UI_RULES.md), controls in [06_WORKBENCH_CONTROLS_UI.md](06_WORKBENCH_CONTROLS_UI.md); how the code implements labels and units: [`PLOT_DISPLAY_SPEC.md`](../docs/architecture/workbench/PLOT_DISPLAY_SPEC.md).

## Text Style

- `[HARD][must]` **Arial only.** All figure text — title, axis titles, tick labels, legend, colorbar labels, scale bar, data/point labels, math annotations (sub/superscripts, Greek letters) — uses the Arial family. Regular, Bold and Italic may coexist. The one exception is the mark 待核对 on a raw-value plot, whose characters Arial does not have; the system font supplies them.
- `[HARD][must]` **Pure black or pure white only.** Text color is opaque `#000000` or `#FFFFFF`. No gray, no series/curve color, no translucent text. Anti-aliasing fringe pixels do not count as a violation.
- `[HARD][must]` **No text stroke, no text shadow.**
- `[HARD][must]` Text outside the plot area is black by default. The in-figure AFM scale bar keeps its black/white choice (white default).
- Font size stays user-adjustable through the existing controls. This spec sets no global size cap.
- Curves, markers, colorbar gradients, axis lines, scale-bar bar and auxiliary grid lines are **not** text and keep their own colors.
- Preview, PNG and PDF share the same text style; no render path may style text on its own.

## Layout

- Where a title is drawn (the Workbench draws none, specs/06 CS-9; saved Plots keep theirs), it is not bold by default (`WorkbenchChartStyle.titleBold`).
- Axis titles are centered on the plot drawing area, not the full image.
- Font sizes are shared global plot defaults, not workflow physics.
- `[HARD][must]` **The default legend position does not hide data.** With no dragged position and no chosen anchor, the legend takes the first corner (top-right, top-left, bottom-right, bottom-left) whose box touches no point or line. If every corner is blocked, it stays top-right and the y range gets headroom above the data (automatic upper bound only; a fixed bound is never changed). A position the user chose is never moved, and saved Plot images are not rewritten. A Plot saved with the automatic rule records that in its manifest (`legendAutoPlaced`), so a redraw runs the same rule on the same data and matches the saved picture; a stored Plot without the mark is redrawn with the legend top-right, as it was saved. The legend box is measured from the text the renderer draws. The one rule is `PlotLegendPlacement`, used by the live Plot, saved Plots, automatic plots and figure sets, on single-axis and dual-axis plots alike (a dual-axis plot checks the curves of both axes).
- Tick targets are approximate targets, not guaranteed exact counts.

## Axis Labels and Units

- `[HARD][must]` A default label comes from the quantity's physical identity plus display policy, never invented per call site and never chosen by unit alone. Two quantities that share a unit keep separate labels.
- `[HARD][must]` A label states the unit of a number that is already converted; choosing a label never converts a value. Every scale factor is applied to the values and tested together with its label.
- `[HARD][must]` Display labels are never used as stored data keys. The AHE stored metric names `"Hc"` and `"R_AHE"` stay exactly as they are and are never derived from display labels.
- Batch loop figures (all devices of a Sample at one temperature, harmonic and excitation condition, `analyze figures`): one loop is one colour, one solid line and one label, both field directions drawn and not distinguished; the 0° device is always the first colour; a closed frame, no grid, no title inside the picture (the caption says what it is); the signal in Ω, mΩ or μΩ by size, not as `2e-4`; processed (centred, linear background removed) by default, recorded values on request; the field range is the Sample's full range. They need no HFE, WA, Hc or fit; those lines are drawn only when asked for.
- A raw overlay of several devices is drawn as recorded, except when the devices carry different constant offsets and the tallest loop would fill less than 15% of the plot height. Then each device is shifted by one constant (its loops centred on zero, so up and down branches and repeats keep their relative position), and the caption names the shift of every device with its value in the unit of the vertical axis (the legend holds the device name only). The stored curve values stay as recorded; processed and fit views are never shifted.
- Labels may carry `math:` markup (`_{…}` subscript, `^{…}` superscript). Every render path draws the markup; the `math:` prefix and raw braces never appear in a figure.

Default labels and display units (stored values are SI; the conversion goes through `UnitBook`):

| Quantity | Where | Default label | Default display unit |
|---|---|---|---|
| External magnetic field | 3ω field sweep, AHE | `μ₀H (…)` | mT when max \|value\| < 1 T, otherwise T |
| Coercive field | 3ω Hc vs T | `μ₀Hc (…)` | mT when max \|value\| < 1 T, otherwise T |
| Device angle | 3ω RAHE vs device angle | `Ψ (deg)` | deg |
| Angle offset | XY Rotation | `φ (deg)` | deg |
| Scaling Law x | 3ω Scaling Law | `σ_{xx}^{2} (…)` | kS²/cm² |
| Scaling Law y | 3ω Scaling Law | `E_{AHE}^{3ω} / (E_{xx}^{3}·σ_{xx}) (…)` | mΩ·μm³/V² |
| Temperature Dependence left | 3ω Temperature Dependence | `E_{AHE}^{3ω} / E_{xx}^{3} (…)` | μm²/V² |
| Temperature Dependence right | 3ω Temperature Dependence | `σ_{xx} (…)` | kS/cm |

- The user can change the display unit of any convertible axis to another unit of the same dimension. Plotted values, ticks, fit values and the unit in the default label all convert together; stored values never change.
- The Temperature Dependence left quantity `E_AHE³ω / E_xx³` is a different ratio from the Scaling Law y quantity `E_AHE³ω / (E_xx³·σxx)` and is never merged with it.
- A label the user typed always wins over the default. A plot with no typed label shows the current default label, also when restored from an older Pack. Changing a default label never rewrites a stored Pack, key or user label.

## Raw-value plots

Raw-value plots (`raw-plots draw`) show a measurement as it was recorded, before any analysis.

- One horizontal axis per figure and one figure per recorded signal. A sweep out and back, or repeated, is one curve; a new figure starts only when a held condition changes.
- The numbers are the recorded ones in readable units: no centring, background removal, smoothing, averaging or sign change, and no judgement of noise. A doubtful figure is drawn like any other, and 待核对 stands at the end of its title; the reasons are in its record.
- The title names the Sample, device, temperature and the recorded column. There is no legend.
- Vertical axis: `V_{X}^{nω}` or `V_{Y}^{nω}` for a lock-in voltage (without `nω` when the harmonic is not known; a harmonic taken from the file name is marked 待核对), `R_{xx}` or `R_{xy}` when the Dataset says which, otherwise `R`. Horizontal axis: `μ₀H`, `Temperature`, `Current`, `Sample position (deg)` as recorded by the instrument, or `Frequency`.

## Compatibility

- Old Packs and user settings that carry a non-Arial `plotFontName` / `plotBoldFontName` (e.g. Times New Roman) must still decode. They are resolved to Arial at render time; the stored value is never a reason to emit a non-Arial face.
- Old Packs or code that request a colored/gray text color are resolved to black (white only when white is requested).

## Single Entry Points

| Concern | Entry point | Location |
|---|---|---|
| Font family + text color resolution, shared text line factory | `PlotTextPolicy` | `Sources/SpinLabApp/Workbench/Plot/PlotTextPolicy.swift` |
| Per-figure style carrier (sizes, font slots, transparent bg) | `WorkbenchChartStyle` (`ctFont`; `makeTextLine` is its extension in `PlotTextPolicy.swift`) | `Sources/SpinLabApp/Workbench/Plot/WorkbenchChartStyle.swift` |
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
