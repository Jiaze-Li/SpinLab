# AFM Dataset Contract

The AFM Input Adapter boundary and the canonical dataset everything downstream builds on.
Heatmap never sees a type defined here. Workflow use: [workflows/afm/ASSEMBLY.md](../workflows/afm/ASSEMBLY.md).

```
.ibw bytes → IBWReader.read(_:) → IBWWave             (byte decode, no AFM meaning)
           → AFMInputAdapter.build(from:sourceRef:) → CanonicalAFMDataset
           → AFM processing → ProcessedAFMChannel
           → AFMHeatmapPayloadBuilder → HeatmapPlotPayload
```

Files: `Sources/SpinLabApp/Library/Assets/AFM/` (`IBWReader`, `AFMInputAdapter`,
`CanonicalAFMDataset`, `AFMLengthUnit`, `AFMNoteFields`, `AFMChannelResolver`,
`AFMDatasetCodec`).

## IBW Input

- Igor Binary Wave version 5, little-endian, `NT_FP32` only; 384-byte header
  (`BinHeader5` 64 + `WaveHeader5` 320), checked against Igor's TN003.
- Shape: dimension 0 = fast-scan X, 1 = slow-scan Y, 2 = channel count (0 or absent = 1).
  Storage is column-major: index = x + y·nX + channel·nX·nY.
- Calibration per spatial dimension: `sfA[d]·index + sfB[d]`.
- Channel labels: dimension-2 labels (32-byte blocks); label 0 is the whole-dimension label
  (ignored), label k is channel `sourceIndex = k − 1`.
- Each failure is a distinct `IBWReadError` (truncated, big-endian, version, checksum, numeric
  type, malformed dimensions, label count); a file is never silently reinterpreted. Preview
  thumbnails are never read as data.

## `CanonicalAFMDataset`

`{ sourceRef, title (wave name), xCoordinates, yCoordinates, channels, sourceMetadata }`;
`CanonicalAFMChannel { id, sourceIndex, sourceLabel, semanticTypeRaw, displayLabel, values,
canonicalUnit, sourceUnit, provenance }`. All are `let`-only `Codable` value types.

- X/Y are explicit µm arrays computed once from the calibration, never re-derived from length.
- `values[y][x]` is exactly nY × nX (y = slow-scan row, x = fast-scan column); no transpose.
- `id` comes from `sourceIndex` + `sourceLabel`, never from `displayLabel`, so it survives
  renaming and pack/restore.
- `semanticTypeRaw` is the note's `Channel<N>DataType` (1-based N → `sourceIndex = N − 1`);
  nil when absent or `None`.
- Processing never mutates the dataset; every reprocess starts from the immutable source matrix.

## Units

Interpreted once, in `AFMInputAdapter` / `AFMLengthUnit`, only from IBW unit fields — never
from the file name, label or semantic type.

- X/Y: `dimUnits[0]` / `dimUnits[1]` (blank = metres) converted to µm from m, mm, cm, µm, nm, Å.
- Values: the wave's single `dataUnit` (shared by all channels). A known length unit converts
  every channel to nm (`canonicalUnit = "nm"`); anything else passes through unchanged with
  `canonicalUnit == sourceUnit`. A non-length channel is never labelled nm.

## Default Channel (`AFMChannelResolver.resolveDefaultChannel(in:)`)

1. first channel whose semantic type equals `height` (case-insensitive);
2. else first channel whose `sourceLabel` contains `height`;
3. else the first channel, with a warning;
4. no channels: no default, warning only.

## Provenance

`AFMSourceProvenance { sourceFilePath, waveName, sourceWidth, sourceHeight, rawNote }`.
`AFMChannelProvenance` keeps the note's per-channel `Planefit`, `PlanefitOrder`,
`FlattenOrder`, `Planefit Offset`, `Planefit X Slope`, `Planefit Y Slope` (0-based index)
verbatim. Provenance is shown in the run trace only and never seeds processing defaults.

## Downstream Must Not

- mutate a `CanonicalAFMDataset` or its channels;
- import anything from `Workbench/Workflows/AFM/Logic/` into Heatmap code — the only contact is
  `HeatmapPlotPayload`;
- parse IBW units or decide µm/nm conversion outside `AFMInputAdapter` / `AFMLengthUnit`.
