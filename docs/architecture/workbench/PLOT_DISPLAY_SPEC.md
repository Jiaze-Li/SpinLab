# Workbench Plot Display Labels and Units — Implementation

The rules for what a figure shows (which label and unit each quantity uses, the literature conventions, override behaviour) are in [specs/05 § Axis Labels and Units](../../../specs/05_PLOT_RULES.md#axis-labels-and-units). This document covers only how the code implements them.

Scope: all Workbench plot-producing code (payload builders, renderers, axis mapping, label/legend constants, numeric unit conversions).

---

## 1. Entry points

- `WorkbenchPlotDisplayVocabulary.label(for:context:)` is the single source of default labels. For the magnetic-field unit dimension, `WorkbenchPlotDisplayVocabulary.magneticFieldLabel(for:context:unit:)` is a separate entry point (see §8 for why). No renderer or use case hardcodes an axis/legend string that the vocabulary already defines for the same quantity.
- Each quantity is a `WorkbenchPhysicalQuantity` case. Quantities that share a unit (e.g. `deviceAngle` / `angleOffset` in deg, `externalMagneticField` / `coerciveField` through `MagneticFieldUnit`) stay separate cases with separate label entries.
- Every numeric transform is a named value applied at payload construction, never inside a label string.

## 2. Ownership of the display concepts

| # | Concept | Question it answers | Owner | Example |
|---|---|---|---|---|
| 1 | Workflow data lookup key | Which column/field in the raw or sidecar data does this come from? | Workflow adapter | `rawMagneticFieldColumn`, a sidecar condition name |
| 2 | Physical quantity identity | What physical quantity is this, independent of file format or workflow? | Shared vocabulary | `externalMagneticField`, `coerciveField` |
| 3 | Raw unit | What unit is the value in as it comes out of the file/parser? | Workflow adapter | Oe, A, raw ADC counts |
| 4 | Display unit | What unit should a human see it in? | Vocabulary default or plot parameter override | T, mT, Ω |
| 5 | Numeric display scale | What converts raw unit → display unit? | Vocabulary default or special-case policy | Oe→T `×1e-4`, T→mT `×1e3` |
| 6 | Default display label | What string is shown when nobody has customized anything? | Vocabulary | `μ₀H (T)`, `Temperature (K)` |
| 7 | User display-label override | What did the user type into a label field for this plot? | Plot parameter | a custom axis title |
| 8 | Special-case policy | Does this quantity opt out of the generic labels? | Vocabulary exception list | Scaling Law, Temperature Dependence (§4) |

A workflow adapter is responsible only for #1 and #3 and looks up #2 from the vocabulary.

## 3. Magnetic field

- `WorkbenchMagneticFieldUnitConverter.convert(_:from:to:)` (units `MagneticFieldUnit`: `.oersted` / `.tesla` / `.millitesla`; canonical raw unit Oe) and `magneticFieldLabel(for:context:unit:)` implement the field labels.
- **Storage unit of record is Tesla, for 3ω and AHE.** Raw PPMS field columns may be Oe; each workflow converts Oe→T (`×1e-4`) once at its ingestion boundary (`ThreeOmegaFitUseCase.process()`), and no render or manifest path converts again. New 3ω packs record `magneticFieldStorageUnit = "T"`; a pack without the marker is legacy Oe and is normalised only on restore (`ThreeOmegaIngestionResult.normalizedToInternalTesla()`), never on save. `V564ThreeOmegaMagneticFieldStorageUnitTests.swift` owns the Oe→Tesla assertions.
- 3ω field-sweep x-axis (`ThreeOmegaPlotRenderer.makeR1omegaPayload`) passes `hField` through (already T); only the label is computed there.
- 3ω Hc-vs-T y-axis (`ThreeOmegaPlotRenderer.makeHcPayload`) scales `hc1omega`/`hc3omega` T→mT for display. `V556MagneticFieldUnitConversionTests.swift` locks this scaling and the labels.
- AHE: `AHEAxisDetector.semanticXField` (`"H (T)"`) is not routed through `magneticFieldLabel`, because the same string is a `WorkbenchAxisMapping` lookup key (§7, §8). `V556AHELabelKeyBoundaryRegressionTests.swift` locks this boundary.

## 4. Special-case policies

- **Scaling Law** axes: `ThreeOmegaPlotRenderer.makeScalingPayload`. `V556TemperatureDependenceDisplayConventionTests.swift` proves its labels and values are unaffected by the Temperature Dependence implementation.
- **3ω Temperature Dependence** (dual-axis): `ThreeOmegaPlotRenderer.makeTemperatureDependencePayload` applies the named constants `ThreeOmegaPlotRenderer.temperatureDependenceLeftYDisplayScale` (`1e14`) and `.temperatureDependenceRightYDisplayScale` (`1e-5`) to `leftY`/`rightY` at payload construction. Labels come from `WorkbenchPlotDisplayVocabulary.label(for: .temperatureDependenceERatio, ...)` and `.label(for: .sigmaXX, ...)`; both quantities are used only by this tab. Regression-tested in `V556TemperatureDependenceDisplayConventionTests.swift`.
- **Device angle vs angle offset**: separate `WorkbenchPhysicalQuantity` cases `deviceAngle` and `angleOffset`.

## 5. Dataflow

```
Raw file
  → Workflow adapter / physics mapping   (owns: lookup key, raw unit)
  → Typed analysis result                (carries: physical quantity identity + values)
  → Plot parameters                      (resolves: display unit, scale, label —
                                           from vocabulary defaults, special-case
                                           policy, or a stored user override)
  → Control panel edits                  (writes: user display-label override)
  → Renderer reads parameters            (read-only: never re-derives a label or scale,
                                           never reaches back into the raw physics mapping)
  → Plot / manifest / export
```

The direction is one-way. The on-screen render and the manifest/export path read the same label constants (`ThreeOmegaPlotRenderer` static labels, sourced from `WorkbenchPlotDisplayVocabulary`), not separate string literals.

## 6. `math:` label markup

`MathMarkupRenderer` is the single parser. `WorkbenchChartRenderer` (`drawLeftAlignedMarkup` / `drawCenteredMarkup` / `drawRotated90Markup`), `HeatmapRenderer` and `DualAxisChartRenderer` all check `MathMarkupRenderer.isMathLabel`, then use `.extractMathMarkup` / `.makeLine`. In `DualAxisChartRenderer`, all four draw primitives (`drawCentered`, `drawLeftAligned`, `drawRightAligned`, `drawRotated`) go through its single `makeLine`. Regression-tested by source scan in `V556DualAxisMathMarkupRenderingTests.swift` and `V820HeatmapRenderPathTests`.

Vocabulary labels keep the `math:` prefix; the renderer interprets it. Plain labels are unaffected because `isMathLabel` only matches the prefix.

## 7. Protected boundaries

- AHE stored metric keys `"Hc"` and `"R_AHE"` (`AHEWorkspaceStore.swift`) are locked by `V556AHELabelKeyBoundaryRegressionTests.persistedMetricKeysRemainLiteral` and `displayLabelsAreDistinctFromPersistedMetricKeys`.
- Override behaviour: `ThreeOmegaPlotRenderer.yLabelOverride` still wins over the default (`V556TemperatureDependenceDisplayConventionTests.explicitOverrideStillWins`). Renderers re-resolve the default label from the vocabulary at render time instead of storing a resolved string, so older packs without an override show the current default. `V556PhaseA7PackRestoreLabelDefaultTests` and `V563WorkflowStateBoundaryTests` (`_refreshManifestPayloads` / `renderTemperatureDependence`) cover both directions.
- Label changes are display-layer only (label string + display transform at payload construction); they do not change pack schema, restore contracts or stored keys.

## 8. Known gaps

- **AHE display/key coupling.** `AHEAxisDetector.semanticXField` / `.semanticYField` are both display labels and `WorkbenchAxisMapping` lookup keys. Separating them needs a key/label design first; until then the AHE field label stays as is (§3). Background: [AHE label/key audit](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/workbench/AHE_LABEL_KEY_AUDIT.md).
- **Two label entry points.** `label(for:context:)` cannot change its output for `.externalMagneticField` / `.coerciveField` without affecting AHE lookup keys, which is why `magneticFieldLabel(for:context:unit:)` exists. New callers use `magneticFieldLabel` for these two quantities.
- **Run-trace / provenance strings.** `ThreeOmegaWorkspaceStore+Plotting.swift` maps `"H (Oe)"` as a raw provenance record, not a display axis; it is outside the vocabulary.
- The vocabulary source still carries `// Future target label` comments (e.g. on `.angleOffset`). They are not current labels; the current labels are in specs/05.
