# Workbench Plot Display Labels and Units — Implementation

What a figure shows (labels, display units, override behavior) is ruled by [specs/05 § Axis Labels and Units](../../../specs/05_PLOT_RULES.md#axis-labels-and-units). This document covers only how the code implements it, for all plot-producing code: payload builders, renderers, axis mapping, label constants and unit conversion.

## Ownership

| Concept | Owner |
|---|---|
| Raw data lookup key (column, sidecar condition) and raw unit | Workflow adapter |
| Physical quantity identity (`WorkbenchPhysicalQuantity` case) | Shared vocabulary |
| Display unit and numeric scale | Vocabulary default, a per-quantity user choice, or a special-case policy |
| Default label | Vocabulary |
| User label override | Plot parameter (`TabRenderState` / renderer override) |

Quantities that share a unit stay separate cases (`deviceAngle` / `angleOffset`; `externalMagneticField` / `coerciveField`). Data flows one way: adapter → typed result → plot parameters (unit, scale, label) → renderer. Renderers read parameters only; they never re-derive a label or scale and never reach back into the raw mapping. On-screen render and manifest/export read the same vocabulary labels.

## Entry Points

- `WorkbenchPlotDisplayVocabulary` (`Plot/Display/WorkbenchPlotDisplayVocabulary.swift`) is the single source of default labels: `label(for:context:)`, `plotLabel(...)`, `plainTextLabel(...)`, `temperatureValueLabel`, `unitSpec(for:)`, `defaultDisplayUnit(for:)`. No renderer hardcodes a label the vocabulary defines.
- Every convertible quantity has a `PlotAxisUnitSpec` in `axisUnitSpecs`. `validate` accepts or rejects a typed unit; `convertFromStored` converts through `UnitBook.convert`, the one conversion engine. A scale is applied to values at payload construction, never inside a label string.
- `WorkbenchDisplayUnitSettings` (`Plot/Display/WorkbenchDisplayUnitSettings.swift`) holds the user's per-quantity display-unit choices (non-default only) in each Cartesian XY workflow store; `unit(for:defaultOverride:)` resolves a choice or the default. Only 3ω packs serialize it (`displayUnits`); in AHE, IV, RT and XY Rotation it is session state.

## Magnetic Field

- Storage unit is Tesla. Raw PPMS fields in Oe are converted once at ingestion by `UnitBook.convert` (`ThreeOmegaFitUseCase.process(file:deviceOverride:)`, `IngestAHESelectionsUseCase`); no render or manifest path converts again.
- 3ω packs carry `magneticFieldStorageUnit` (`ThreeOmegaIngestionDomain.swift`). A pack without the `"T"` marker is legacy Oe and is converted on restore and overlay load by `normalizedToInternalTesla()`; `normalizedForPackSave()` is a save-time backstop that only converts a result still marked Oe. Guard: `V564ThreeOmegaMagneticFieldStorageUnitTests`.
- Labels: `label(for:context:)` is the one path for `.externalMagneticField` (`μ₀H (unit)`) and `.coerciveField` (`μ₀Hc (unit)`) in every context, whether the unit is the policy default or a user choice; `plainTextLabel(for:unit:)` only passes a typed `MagneticFieldUnit` through it. Renderers pass the resolved unit (user choice, else the policy unit), never a separate label for the override case. Guard: `V557MagneticFieldMagnitudeDisplayUnitTests`.
- Default display unit: `WorkbenchMagneticFieldDisplayPolicy.preferredUnit(canonicalTeslaValues:)` (`SpinLabDomain/PhysicalQuantity/MagneticFieldUnit.swift`) returns mT when max |B| < 1 T, otherwise T (T for no values); `preferredUnit(values:sourceUnit:)` does the same from another source unit. AHE, the 3ω field sweep and the 3ω Hc-vs-T axis use it unless the user chose a unit; the controls pass it as `defaultOverride`, so clearing a choice returns to it. Both quantities share one `PlotAxisUnitSpec` whose static `defaultDisplayUnit` is the policy's no-data unit (T) and whose `defaultFollowsFieldMagnitude` makes `WorkbenchDisplayUnitSettings.restore` keep every stored field choice (a stored T or mT cannot be told apart from the default without the data). The 3ω run trace falls back to these labels before any payload exists. Guards: `V557MagneticFieldMagnitudeDisplayUnitTests`, `V556MagneticFieldUnitConversionTests`.

## Special Cases

- 3ω Scaling Law (`ThreeOmegaPlotRenderer.makeScalingPayload`) and Temperature Dependence (`makeTemperatureDependencePayload`, dual-axis) use the specs/05 default labels and units through `PlotAxisUnitSpec`; Temperature Dependence converts `leftY` / `rightY` through `PlotAxisUnitSpec.convertFromStored` with labels from `plotLabel(for: .temperatureDependenceERatio / .sigmaXX, ...)`. Guard: `V556TemperatureDependenceDisplayConventionTests`.
- 3ω field sweep `makeR1omegaPayload` and Hc vs T `makeHcPayload` compute only unit and label; values are already Tesla.

## `math:` Markup

`MathMarkupRenderer` is the single parser. `WorkbenchChartRenderer` (`drawLeftAlignedMarkup`, `drawCenteredMarkup`, `drawRotated90Markup`), `HeatmapRenderer` and `DualAxisChartRenderer` (all draw primitives through one `makeLine`) check `isMathLabel`, then use `extractMathMarkup` / `makeLine`. Vocabulary labels keep the `math:` prefix; plain labels are untouched. Guards: `V556DualAxisMathMarkupRenderingTests`, `V820HeatmapRenderPathTests`.

## Protected Boundaries

- AHE metric keys `"Hc"` / `"R_AHE"` (`AHEAxisDetector.swift`) stay literal and distinct from display labels. Guard: `V556AHELabelKeyBoundaryRegressionTests`.
- A user override wins (`V556TemperatureDependenceDisplayConventionTests.explicitOverrideStillWins`). Renderers re-resolve the default at render time instead of storing it, so an old pack without an override shows the current default (`V556PhaseA7PackRestoreLabelDefaultTests`, `V563WorkflowStateBoundaryTests`).
- Label changes are display-only: no pack schema, restore contract or stored key changes.
- `AHEAxisDetector.displayXField` / `displayYField` are vocabulary plain-text labels used only as the display text of the stored `AHEIngestionResult.defaultAxisMapping`; no lookup or identity key reads them. Background: [AHE label/key audit](https://github.com/Jiaze-Li/SpinLab/blob/255d2bf11652363a4d9d7d24dee8b17c2f02fb44/docs/architecture/workbench/AHE_LABEL_KEY_AUDIT.md).
