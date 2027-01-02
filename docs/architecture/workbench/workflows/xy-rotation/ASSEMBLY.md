# XY Rotation Workflow Assembly

Longitudinal (Rxx) and transverse (Rxy) resistance versus in-plane rotation angle φ.
Common search, selection, lifecycle, plot and save mechanics are not restated here.

## Identity

- Workflow ID `XY` (`WorkflowKey.xyRotation`); Rule Book condition fields include `phiOffset`
  and `temperature`. No secondary input slots. `WorkbenchV2InputRegistry` uses the archive name for search.

## Input Adapter

`IngestXYRotationSelectionsUseCase` and `analyze options` check stored columns, independently of the archive name.
Workbench deduplicates by Dataset ID and checks the owning Sample, confirmed file channel and temperature.
A faithful table must match the declared Zurich Position layout or the PPMS labels below.
An empty optional bridge leaves only Rxx. Mapped tables use a rotator sweep axis, DC Rxx and optional DC Rxy.
The retained readings must still cover a full turn. The sweep measures stage position (`rotatorAngle`) in degrees. The device orientation stays fixed during a sweep.

| Format | Parser | Mapping |
|---|---|---|
| Zurich `.lvm` | `XYRotationLVMParser` (over `ZurichLVMLoader`) | col 0 angle (deg); col 1 V1ω_X; col 5 V2ω_X; col 9 1st R_H. `I_rms = mean(col1 / col9)` over the first rows; `Rxx = col9`; `Rxy = col5 / I_rms` |
| PPMS `.dat` | `XYRotationDATParser` | `Sample Position (deg)` → angle (no fallback name); `Bridge 2 Resistance (Ohms)` → Rxx; `Bridge 3 Resistance (Ohms)` → optional Rxy (a row is kept only if Bridge 3 is valid when that column exists) |

- Temperature: confirmed Dataset condition.
- φ offset: the hit's `phiOffsetDeg` (condition `phiOffset`, or legacy `shift`) becomes the
  sweep's `defaultPhiOffset`.
- Device: confirmed device; mixed devices warn and the first sorted one is used.
- Warnings (file skipped): "No files selected."; unsupported extension; parse failure (LVM: no
  rows, no temperature, `I_rms` not derivable, unsupported column layout; DAT: missing angle or
  Rxx column, no valid rows, no temperature).

## Plot

`XYRotationPlotComputation` / `XYRotationPlotRenderer`, Cartesian XY path, three tabs:
`Rxx + Rxy vs φ` (default combined vertical dual-panel figure rendered via
`WorkbenchMultiPanelRenderer.renderVertical` with shared `φ (deg)` 0–360°, 90° tick axis;
the `Rxy` panel is omitted when no sweep has `Rxy`), plus `Rxx vs φ` and `Rxy vs φ`
(x `φ (deg)` fixed 0–360 with `xTickStep = 90`, y `Rxx`/`Rxy` in Ω). The Rxy tab has no
payload when no sweep has Rxy.

Per sweep, in order: optional linear detrend (subtract the straight line through the first and
last points); optional center baseline (subtract the mean); φ rebase (subtract the offset, wrap
to [0, 360), sort) with periodic ghost points mirrored past both ends; stacking by
`.uniformGapVertical(gapFraction: minGapFraction)` (default 0.3). Series are reorderable
(`AlignXYSeriesOrderUseCase`), labelled by temperature. Chart height grows with sweep count.

- Default title template `#tab #device #sample`; Gap only (default 0.3), legacy Stack ignored
  on restore (specs/06 CS-35a).
- Specific controls (`XYRotationSpecificControls`): Data Correction (Center, Detrend), Plot
  Annotation (`x = 180` reference line, `showAuxiliaryLine180`), per-sweep φ offsets
  (`phiOffsetOverrides`, editable after analysis, re-render the active tab).

## Save and Pack

XY Rotation supports Save Analysis. It has no formal Plot save or metric write. `XYRotationPackConfig` stores `phiOffsetOverrides`, `centerBaseline`,
`linearDetrend`, `activeTab`, `titleTemplate`, `minGapFraction`, `showPlotGrid`,
`showAuxiliaryLine180`, `legendAnchor`, `seriesRenderMode`, `chartStyleOverrides`, `tabStates`,
`cachedSearchResults`, `selectedSearchResultIDs`, `searchQueryText`. `XYRotationPackResult`:
`ingestionResult`; restore applies offsets and flags before re-rendering both tabs.

## Tests

`V420XYRotationTests`, `XYRotationPlotComputationTests`,
`V537XYSearchSnapshotConsumptionTests`, `V537WorkflowShellPhase4Tests`,
`V537PackRestoreModuleBoundaryTests`, `GapOnlyStackingTests`.
