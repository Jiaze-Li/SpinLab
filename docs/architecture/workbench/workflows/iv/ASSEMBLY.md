# IV Workflow Assembly

Lock-in harmonic voltage versus drive current, with an optional power-law fit and an
optional angle-dependence view. IV plots voltage against current; it never divides V by I.

## Identity

- Workflow ID `IV` (`WorkflowKey.iv`), display name `IV`, condition fields `device`,
  `temperature`, `field` (Rule Book). No secondary input slots, no optional panels.
- `WorkbenchV2InputRegistry` uses the archive name for search. Workbench and `analyze options` use the same column checks.
- Read by Dataset ID with the owning Sample, confirmed file channel and temperature. The faithful Zurich table must declare Current followed by both lock-in groups, 1st R_H and Frequency_after in the order below. Mapped tables require peak 1ω current as the sweep axis (canonical mA converted to A) and RMS voltage X/Y for both orders. Never reopen the Source.

## Input Adapter

| Field | Contract |
|---|---|
| Format | Zurich Instruments `.lvm` (same container as XY Rotation and 3ω), loaded by `ZurichLVMLoader`; IV needs at least 11 columns (it reads column 10) |
| Parser | `IVLVMParser.parse(fileURL:temperatureOverride:fieldOverride:)` / `parseWithDiagnostics` |
| Columns | 0 current (A, peak); 1/2 1st X/Y (V); 5/6 2nd X/Y (V); 3/4/7/8/9/10 kept as audit arrays (`firstR`, `firstTheta`, `secondR`, `secondTheta`, `firstRH`, `frequencyAfter`) |
| Conditions | confirmed `temperature` → `IVSweep.temperatureK`, `field` → `fieldT`, `device` → `IVIngestionResult.device`; a file with no resolvable temperature is rejected, never read as 0 K |
| Output | `IVIngestionResult { sweeps, device, warnings, ch1State, ch2State }` from `IngestIVSelectionsUseCase` |

Warnings: no files ("No files selected."); parse failure per file (file skipped); unsupported
column layout; mixed devices (first one used).

## Channel Mapping

Per channel, ingestion scores median |X| against median |Y| across all sweeps:
`autoComponent = scoreX >= scoreY ? .x : .y`, confidence = max/min (1.0 when undefined).
`IVChannelMappingPolicy`: the user's explicit choice of component is final and carries to the
next sample; when a new file's detected component differs, the run warns instead of
changing it. A component change re-renders; it never re-parses.

## Plot

`IVPlotComputation` is the computation entry; `IVPlotRenderer` builds payloads
(`makeFirstHarmonicPayload(s)`, `makeSecondHarmonicPayload(s)`) on the Cartesian XY path.

| Tab | Display | Y |
|---|---|---|
| `IVWorkbenchTab.voltage` | `1st / I` | selected ch1 component |
| `IVWorkbenchTab.resistance` | `2nd / I` | selected ch2 component (raw voltage; the case name is historical) |

- X = current in mA: `xCurrentBasis` Peak (×1000) or RMS (×1000/√2), display-only. Voltage
  displays in mV by default; current and voltage units follow the store's display-unit
  settings when no fit is active.
- Series label = temperature; every series carries `sweep.sampleMetadata` so legends come from
  `LegendDimensionResolver`. IV never sets `legendDimension` and has no local legend or
  reorder logic.
- Default title template `#tab #device #sample`. Gap only (`minGapFraction`, default 0);
  legacy Stack values are ignored on restore (specs/06 CS-35a). `1st / I` defaults to scatter
  with hollow markers and attaches an automatic black dashed OLS linear-fit overlay
  (`#ivLinearFit`, reusing `RawPlotLoop.ivLinearFit`) when `fitMode == .none`.
- Specific controls (`IVSpecificPlotControls`): Input (Peak/RMS), Channel Assignment
  (component and confidence), Fitting (power-law mode, Zero at I=0), Angular Analysis.

**Power-law fit** (`IVPowerLawFitAdapter` over PowerLawFit). Mode None/1ω/2ω/3ω plots and fits
V (mV) against X = Iⁿ (mAⁿ); points and fit line share that X. "Zero at I=0" fits
y = a·X + b once and subtracts the same b from points and line (no constrained refit). The
fit line is a `WorkbenchPlotSeriesOverlay`.

**Angle dependence** (`Workbench/Modules/IVAngleDependence`, IV-owned). When
`angularPlotEnabled`, the active tab's payload is replaced in place (no new tab) by
a_n(Ψ) = V^{nω}/(I^ω)^n: one free-intercept PowerLawFit slope per sweep, one point per sweep.
- IV resolves each sweep's angle from `sampleMetadata["device"]` with
  `ThreeOmegaDeviceAngleParser` (e.g. `45deg`); the module never reads metadata. A sweep with
  no angle is excluded with a diagnostic.
- Requires a fit mode other than None. Duplicate angles are never merged or averaged: each
  sweep keeps its point and a diagnostic is raised. At least 2 distinct angles
  (`minimumDistinctAngles`) are required; `countDistinctValidAngles` gates the toggle without
  fitting.
- `IVAngleDependenceProjection` owns the angle-view labels; the legend label uses the
  `math:` prefix (manifest gets plain text) and the same fraction as the y-axis label.
- Optional harmonic fit overlay (`IVAngularFitAdapter` over AngularFit, `angularFitMode`,
  `angularFitFold`) is additive and never changes the scatter series.

## Save and Pack

IV supports Save Analysis. It has no formal Plot save or metric write. `IVPackConfig` stores `activeTab`,
`titleTemplate`, `minGapFraction`, `showPlotGrid`, `legendAnchor`, `seriesRenderMode`,
`chartStyleOverrides`, `ch1Component`, `ch2Component`, `xCurrentBasis`, `fitMode`,
`zeroAtCurrentOrigin`, `angularPlotEnabled`, `angularFitMode`, `angularFitFold`, `tabStates`,
`cachedSearchResults`, `selectedSearchResultIDs`, `searchQueryText`. `IVPackResult`:
`ingestionResult`. Restore re-applies config and re-renders every tab.

## Tests

`V81IVParserChannelMappingTests`, `IVPlotComputationTests`, `V557IVPowerLawFitIntegrationTests`,
`IVAngleDependenceModuleTests`, `IVAngleDependenceIntegrationTests`,
`IVAngularPlotToggleLogicTests`, `IVAngularFitIntegrationTests`, `V565IVSeriesOrderTests`,
`GapOnlyStackingTests`.
