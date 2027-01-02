# Plot (Scientific Figure) Rules

Scope: every scientific figure SpinLab renders — Cartesian XY, DualAxis, Heatmap (AFM, RSM), CLI batch/raw figures, Web Library, and Web Research — in live preview, PNG, PDF, and SVG. This file is the **single, locked authority** for what is drawn *inside rendered figures*: text style, axis labels, display units, and how each measurement type is laid out ([Raw-value plots](#raw-value-plots), [Combined figures](#combined-figures)). Future rule changes happen here; no second plot specification may be added (enforced by `scripts/check_docs.py`). App chrome is in [04_UI_RULES.md](04_UI_RULES.md), controls in [06_WORKBENCH_CONTROLS_UI.md](06_WORKBENCH_CONTROLS_UI.md); how the code implements labels and units: [`PLOT_DISPLAY_SPEC.md`](../docs/architecture/workbench/PLOT_DISPLAY_SPEC.md).

## Text Style

- `[HARD][must]` **Arial only.** All figure text — title, axis titles, tick labels, legend, colorbar labels, scale bar, data/point labels, math annotations (sub/superscripts, Greek letters) — uses the Arial family. Regular, Bold and Italic may coexist.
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
- Batch loop figures (all devices of a Sample at one temperature, harmonic and excitation condition, `analyze figures`): one loop is one colour, one solid line and one label, both field directions drawn and not distinguished; the 0° device is always the first colour; repeated sweeps of a device keep its colour as solid lines and are told apart by a number in the legend (`0° #1`, `0° #2`) and by shade (`#1` the colour itself, `#2` lighter, `#3` darker), with the same number in the 1ω, 2ω and 3ω figures of one condition, and the caption says that the number is not the order of measurement; a closed frame, no grid, no title inside the picture (the caption says what it is); the signal in Ω, mΩ or μΩ by size, not as `2e-4`; processed (centred, linear background removed) by default, recorded values on request; the field range is the Sample's full range. They need no HFE, WA, Hc or fit; those lines are drawn only when asked for.
- A raw overlay of several devices is drawn as recorded, except when the devices carry different constant offsets and the tallest loop would fill less than 15% of the plot height. Then each device is shifted by one constant (its loops centred on zero, so up and down branches and repeats keep their relative position), and the caption names the shift of every device with its value in the unit of the vertical axis (the legend holds the device name, with the number of a repeat, and no shift). The stored curve values stay as recorded; processed and fit views are never shifted.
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

- One horizontal axis per figure and one figure per recorded signal. A sweep out and back, or repeated, is one curve; a new figure starts only when a held condition changes. Incomplete scans (`incomplete_scan`) are not drawn.
- The numbers are the recorded ones in readable units: no centring, background removal, smoothing, averaging or sign change, and no judgement of noise, jumps, signal size, or lock-in agreement. Figures carry no review mark.
- The title names the Sample, device, temperature and the recorded column. There is no legend.
- Vertical axis: `V_{X}^{nω}` or `V_{Y}^{nω}` for a lock-in voltage (without `nω` when the harmonic is not confirmed by the file or mapping; never guessed from the file name), `R_{xx}` or `R_{xy}` when the Dataset says which, otherwise `R`. Horizontal axis: `μ₀H`, `Temperature`, `Current`, `Sample position (deg)` as recorded by the instrument, or `Frequency`.

## Combined figures

Several curves of one measurement type in one picture, as a comparison page or a paper shows them. Any renderer (app, web page, script) follows this section for such a figure. Until a workflow adopts it, its own document says what it draws; [#918](https://github.com/Jiaze-Li/SpinLab/issues/918) tracks the adoption. Raw-value plots keep their own section above.

![Sample of the curve types, synthetic data](assets/plot_standard.png)

"One figure holds" lists what stays fixed; what varies is one curve each.

| Type | One figure holds | How it is drawn | Axes | Follows |
|---|---|---|---|---|
| AHE | one device; its temperatures vary | stack; black arrows show the field direction on the coldest loop, each beside the branch it belongs to | `μ₀H`; `R_xy` (Ω, mΩ, μΩ) | [Kim](https://arxiv.org/abs/2010.09349) Fig. 2a–d; [Dai](https://arxiv.org/abs/2604.21285) Fig. 3a |
| R–T | one sample; devices or directions vary | overlay at the true values, never shifted; an inset of dR/dT with T_C marked is optional | `T (K)`; `R_xx` or `ρ_xx` | [Bhatia](https://arxiv.org/abs/2610.27791) Fig. 1b; [Ali](https://arxiv.org/abs/2212.00267) Fig. 8a |
| MR | one device; its temperatures vary | stack of 100 × (R(H) − R(0)) / R(0) | `μ₀H`; `MR (%)` | [Ali](https://arxiv.org/abs/2212.00267) Fig. 8b–d ([Bhatia](https://arxiv.org/abs/2610.27791) Fig. 2 overlays) |
| Rotation (XY / YZ / XZ) | one plane (XY, YZ, or XZ); one device with varying temperatures at one merged field, one device with varying merged fields at one temperature, or multiple devices at one temperature and merged field | `R_xx` panel above `R_xy` panel with shared angle axis in detail/lightbox views; temperatures or devices stacked (Gap 0.3, 0° first, wafer separated without compressing patterned devices), fields overlaid; compact Scan-by-plot cards place `R_xx` and `R_xy` side by side with panel titles and condition footnote | `φ (deg)`, 0–360, tick every 90; Ω, or % of the zero-field `R_xx` where that was measured | [Kar](https://arxiv.org/abs/2602.19501) Fig. 3; [Naftalis](https://arxiv.org/abs/1109.5828) Fig. 4b |
| 1ω, 2ω, 3ω loops | one sample, temperature and current; devices vary | one panel per harmonic, side by side, same field range; loops overlaid (batch loop figures above) | `μ₀H`; `R_xy` with its harmonic (Ω, mΩ, μΩ); X for 1ω and 3ω, [Y for 2ω](../docs/architecture/workbench/workflows/three-omega/THREE_OMEGA_PHYSICS.md#1-inputs) | [Kar](https://arxiv.org/abs/2602.19501) Fig. 1c |
| 1ω, 2ω, 3ω loops against temperature | one device and current; temperatures vary | one panel per harmonic, each a stack | as above | [Dai](https://arxiv.org/abs/2604.21285) Fig. 3a–b |
| 1ω, 2ω, 3ω against device angle | one sample, temperature and current; at least three angles | signed values as hollow black markers, a solid red line only from a fit; a polar plot of the absolute value (filled red +, hollow blue −) may stand beside it, never alone | `Ψ (deg)`, 0–360, tick every 90; `R_AHE` with its harmonic | [Ye](https://arxiv.org/abs/2207.08045) Fig. 1c–e; [Zhang](https://arxiv.org/abs/2209.12964) Fig. 2c–g |
| Value against temperature (`R_AHE`, `Hc`) | one device or one comparison | hollow markers joined by a thin line | `T (K)`; the value | [Ali](https://arxiv.org/abs/2212.00267) Fig. 9d |
| I–V | one device and temperature | hollow markers, black dashed linear fit | `I`; `V` | [Zhang](https://arxiv.org/abs/2209.12964) Fig. 2a |
| AFM | one scan | map with scale bar and height colour bar, the app's palette | none | [Kim B.](https://arxiv.org/abs/1710.02791) Fig. 2a |
| RSM | one scan | map with colour bar and named reflections, the app's palette | `Q_x`; `Q_z` | [Ali](https://arxiv.org/abs/2212.00267) Fig. 2 |

- **Lines.** A sweep is one solid line without markers, both field directions in one colour. The frame is closed, without grid or title. Thin grey dashed lines mark H = 0, and y = 0 in an unshifted plot of a signed value.
- **Stack.** The app's Gap rule (`uniformGapVertical`) with Gap 0.3. From the coldest curve up: `offset[0] = 0`, `offset[i+1] = offset[i] + max[i] − min[i+1] + 0.3 × P`, where `P` is the largest peak-to-peak of the figure. The temperature stands in black above the right end of its curve instead of a legend. The caption says that the curves are shifted.
- **Colour.** With n temperatures or fields in the figure, sorted upwards, number i (from 0) takes position i / (n − 1), or 0 when n = 1, on the linear gradient `#1E3A8A`, `#2563EB`, `#0891B2`, `#059669`, `#EA580C`, `#B91C1C` (blue is cold or low). The colour is the same in every panel of the figure. Devices, directions and samples take the app's series colours in order, 0° first.
- **R(0)** is the mean of the up and the down branch at zero field, each interpolated between its two nearest points.
- **Missing data.** Nothing is interpolated or guessed. A missing curve or panel is left out, takes no space, and the caption names it with the reason. A single curve is drawn in the same form without a shift. Without a zero-field value, MR and rotation show the recorded resistance and its unit. Without a fit, markers stand alone.
- **Aspect ratio and panel height.** Single combined figures keep a comfortable aspect ratio near 4:3 (or 1:1), never compressed into flat strips; vertically stacked multi-panel figures (such as XY rotation `R_xx` above `R_xy`) allocate full readable height to each panel.
- **Adaptive height for stacked figures.** Stacked figures (AHE temperature evolution, MR (%), temperature-stacked XY rotation, and harmonic temperature stacks) scale total canvas height dynamically with the number of curves so every curve has sufficient vertical lane height. Each temperature label anchors faithfully to its own curve rather than being pushed upward into a top clump. Callers must not override adaptive stack height with a short fixed height.
- **Physical quantity formatting.** In-figure labels for temperature, magnetic field, and current are formatted to sensible significant figures (for example `50 K`, `8 T`, `500 mT`), never raw floating-point strings such as `8.0000296875 T`.
- **Interactive enlargement.** On web detail views, clicking any combined figure opens an enlarged lightbox view of that figure.
- **Rotation plane isolation.** Partition rotation curves strictly by rotation plane (`XY`, `YZ`, `XZ`); never mix different planes in one figure. Legacy files without an explicit plane token default to `XY` and note that assumption in the caption.
- **Field-tolerance merging.** Group magnetic fields by their formatted significant-figure string (for example `8.00002 T` and `8.00006 T` both merge to `8 T`) before judging whether curves share a field, so small instrument drift never triggers multi-field mode.
- **Rotation scenarios and labels.** (1) Same plane, same device, varying temperature: stack by temperature with right-end temperature labels. (2) Same plane, same device, varying merged field: overlay by field with deduplicated right-end field labels. (3) Same plane, same temperature, same merged field, multiple devices: stack by device angle (`0°` first, `wafer`/non-angle devices separated so `wafer` never compresses patterned devices) with right-end device labels rather than repeating the field.
- **Scan-by-plot vs detail/lightbox layout.** Compact Scan-by-plot rotation cards render `R_xx` and `R_xy` side by side with concise panel titles and a condition footnote to match AHE/R–T card height; detail views and lightboxes keep the standard vertical dual-panel figure with shared `φ (deg)` axis.

The papers are linked, not copied. Where they differ or are silent, this section chooses: Gap (they use about 0 to 0.35), coldest at the bottom, colour by rank, the mean R(0), hollow negative markers. The sample is synthetic data, drawn by `specs/assets/generate_plot_standards.py`; its panel headings are not part of a figure.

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

1. **Plot Style Guard** — `scripts/check_plot_style.sh` scans desktop Swift plot renderer sources for the text rules above and Web JS templates for single-renderer lock (`Resources/WebLibraryTemplate/combined-figures.js`) plus Arial and `#000000`/`#FFFFFF` text with no stroke/shadow. Existing legacy Web drawers (`overview-draw.js`, `topics-harmonics.js`) are tracked in the only-shrinks baseline `scripts/web_plot_style_baseline.json` (#1149). Self-test with deliberately violating Swift and Web fixtures: `scripts/test_plot_style_guard.sh`.
   There is no inline exemption (a `plot-style:allow` comment is ignored and has its own rejecting fixture); the only Swift exemptions are the two owner files, `PlotTextPolicy` and `MathMarkupRenderer`, fixed inside the script.
2. **Single Plot Spec Authority** — `scripts/check_docs.py` rejects any second plot/figure/chart rules, standard, spec, style, convention, or guideline Markdown document outside this file (and the implementation/system docs `PLOT_DISPLAY_SPEC.md`, `PLOT_SYSTEM.md`, and `specs/06_WORKBENCH_CONTROLS_UI.md`).
3. **Behavior tests** — `Tests/SpinLabAppTests/PlotStyleRulesTests.swift` renders real XY, DualAxis and Heatmap output and inspects fonts and pixels (PNG and PDF).
4. **CI** — `.github/workflows/plot-style-guard.yml` runs the guard on every pull request. Making it a *required* status check is a repository-admin setting (Branch protection / ruleset → require check `Plot Style Guard`); the workflow file alone does not enforce merging.
