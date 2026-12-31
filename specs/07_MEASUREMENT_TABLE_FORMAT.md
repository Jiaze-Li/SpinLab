# Standard Table Format `measurement_table_v1`

The single authority for the storage format of standardised Datasets from table-type measurements (PPMS DAT, lock-in LVM, CSV, etc.). Data model principles (K5 Source/Dataset, K7 original files are never rewritten, K12 when unknown, leave it empty) are in [03_DATA_MODEL.md](03_DATA_MODEL.md); this page defines only the format itself.

**Core convention: the standard format does not change with the file format.** A new instrument file format adds only an **adapter** (reads the file) and a **mapping** (a Profile in the Mapping Book that says what each column physically means), and writes the result in this page's format; the standard format is never changed for a particular file. If the format itself must change, bump the version per "Version Rules" below.

## 1. What a Dataset Consists Of

- `format = "measurement_table_v1"`. This name and the file names below never change.
- Two files: `columns.json` (structure and meaning) and `values.bin` (values).
- Each Dataset has exactly one Source (K5). One Source can be cut into several Datasets by fixed test condition (K7; the Mapping Profile's `sliceBy`). Each Dataset is a contiguous block of rows from the same Source in the original row order; the column the slicing is based on must be a numeric column and stays in the Dataset, so each block's condition can be read from its own values. If the same condition combination appears again in a later separate run, it becomes another Dataset whose slice identity carries a `#2`, `#3`, … suffix. Incomplete runs are omitted with a notice while complete runs stay. Continuous sweep axes (field, temperature sweeps) and the several channels of one measurement are not split. The slice identity (which block this Dataset is) is recorded on the Dataset—Source relationship in the asset store, not written into this format.
- The measurement context (workflow, conditions and channels confirmed in the Inbox) is not part of the Dataset itself; codec 2 only stores one **snapshot of what was in effect at standardisation time** for traceability (see §4).

## 2. `values.bin`

- Column-major: all rows of column 1, then all rows of column 2, and so on. Column order matches `columns` in `columns.json`.
- Each value is an IEEE 754 Float64, little-endian. Bit patterns of NaN, ±0 and ±∞ are stored as is; a missing value is NaN, with no filling and no dropped rows.
- The file length must be exactly `column count × rowCount × 8` bytes, or reading fails.

## 3. `columns.json`

Top-level fields:

| Field | codec 1 | codec 2 | Meaning |
|---|---|---|---|
| `codecVersion` | `1` | `2` | See §5 |
| `loaderFormat` | ✓ | ✓ | Adapter family that read the file: `zurichLVM`, `ppmsDAT`, `rsmText`, `delimitedText` |
| `rowCount` | ✓ | ✓ | Number of rows (≥ 0) |
| `columns` | ✓ | ✓ | One entry per column, in the original file's column order; unmapped columns are kept too (including ignored trailing instrument groups such as 21-column LVM columns beyond `ignoreColumnsFromIndex`). In the `delimitedText` reader, pure text columns that cannot be represented as numbers (such as status text) are kept only in the Source and listed by a diagnostic, ragged rows are padded/truncated with diagnostics, mixed non-numeric cells in numeric columns become NaN with diagnostics, and true/false columns are stored as 1/0 with unit `raw("boolean")` |
| `diagnostics` | ✓ | ✓ | Read and standardisation diagnostics: `code`, `message`, optional `columnKey`, `rowIndex` (row number within this Dataset, from 0); a sliced Dataset carries only the diagnostics of its own rows plus whole-file diagnostics |
| `rawMetadata` | ✓ (nullable) | ✓ (nullable) | Facts from the original file: `rawHeaderText`, `firstColumnHeaderName`, `declaredColumnNames`, `detectedDataColumnCount`, `hasTableauMarker`, `extra` (string dictionary) |
| `mappingProvenance` | — | ✓ | Which mapping was used, see §4 |
| `effectiveContextSnapshot` | — | ✓ | Snapshot of the measurement context in effect at the time, see §4 |

Each column:

| Field | codec 1 | codec 2 | Meaning |
|---|---|---|---|
| `stableSourceKey` | ✓ | ✓ | Stable column key in the original file |
| `sourceColumnIndex` | ✓ | ✓ | Column number in the original file (from 0) |
| `rawLabel` | ✓ (nullable) | ✓ (nullable) | Original column name |
| `unit` | ✓ | ✓ | **The actual unit of this column's values in `values.bin`**. In codec 2, mapped columns must use the canonical unit |
| `sourceUnit` | — | ✓ (nullable) | Unit in the original file, for traceability only; values are stored once |
| `physicalQuantityID` | ✓ (nullable) | ✓ (nullable) | Physical quantity identifier; in codec 2 equal to `semantics.quantity` |
| `instrumentChannelLabel` | ✓ (nullable) | ✓ (nullable) | Channel name on the instrument (such as `Bridge 1`) |
| `semantics` | — | ✓ (nullable) | The column's research meaning; `null` = kept faithfully but unmapped, analysis must not read it |

Derived columns (the Mapping Profile's `derivedColumns`, such as the excitation current of 3ω LVM) are not in the original file: `stableSourceKey` is `derivedN`, and `sourceColumnIndex` comes after all the original file's columns.

Units `unit` / `sourceUnit` are written as `{"kind", "value"}`:

| `kind` | `value` values | Canonical unit |
|---|---|---|
| `magneticField` | `oersted`, `tesla`, `millitesla` | `tesla` |
| `temperature` | `kelvin`, `celsius` | `kelvin` |
| `current` | `ampere`, `milliampere`, `microampere` | `milliampere` |
| `resistance` | `ohm`, `kiloohm`, `milliohm` | `ohm` |
| `voltage` | `volt`, `millivolt`, `microvolt`, `nanovolt` | `volt` |
| `angle` | `degree`, `radian` | `degree` |
| `frequency` | `hertz`, `kilohertz` | `hertz` |
| `raw` | The unit text exactly as in the file | — |
| `undeclared` | No `value` | — |

The meaning of units and their conversions come from the global unit table (Units in [01_PRODUCT_RULES.md](01_PRODUCT_RULES.md)); this table only sets which values may be stored in the format.

codec 1 only uses `magneticField`, `temperature`, `current`, `raw`, `undeclared`.

### 3.1 `semantics` (codec 2)

| Field | Values | Notes |
|---|---|---|
| `quantity` | A `PhysicalQuantityID` value, such as `field`, `temperature`, `deviceAngle`, `rotatorAngle`, `current`, `voltage`, `rxx`, `rxy`, `frequency` | Physical quantity |
| `role` | `sweepAxis`, `longitudinal`, `transverse`, `reference`, `excitation`, `frequency`, `auxiliary`, or omitted | Signal role; fixed-condition columns (such as set temperature) have no role |
| `harmonic` | `{"kind":"dc"}`, `{"kind":"order","order":n}` (n ≥ 1), `{"kind":"unknown"}`, `{"kind":"unspecified"}` | DC, lock-in harmonic, fact not confirmed, and not applicable are four different things; `unknown` is never treated as DC |
| `component` | `x`, `y`, `r`, `theta`, or omitted | Lock-in component; `theta` is the phase, with unit family angle |
| `amplitudeBasis` | `rms`, `peak`, `dc`, or omitted | Amplitude basis; standardisation does no peak ↔ RMS conversion, analysis converts explicitly when needed |
| `valueOrigin` | `measured`, `setpoint`, `instrumentComputed` | Measured, set value, or a quantity computed by the instrument program |
| `channelSlot` | `file` or `chN` (N ≥ 1) | Owner slot: `file` = a shared axis or the signal of a single-device file; `chN` = PPMS bridge N |

`deviceAngle` describes the orientation of a device on the Sample. `rotatorAngle` describes the position of the measurement stage, such as PPMS `Sample Position (deg)` or the Zurich XY rotation `Position` column. Only a `rotatorAngle` sweep is checked for a full turn. A calibration offset (`angleOffset`) is separate from both. All three use degrees as their canonical unit.

Valid combinations (checked on read and write; invalid ones are rejected): `rxx` can only be `longitudinal`, `rxy` can only be `transverse`; `longitudinal`/`transverse` are used only for resistance, voltage and current; resistance, voltage and current must be `dc`, `order` or `unknown`, all other quantities must be `unspecified`; DC has no lock-in component; the amplitude basis of current and voltage agrees with the harmonic (a harmonic cannot use the `dc` basis, DC can only use the `dc` basis); resistance is never a set value; the historical identifiers `resistance1omega` / `resistance3omega`, reciprocal-space coordinates and `Hc` cannot be mapped columns. A mapped column's `unit` must be the canonical unit of its unit family.

## 4. Mapping Provenance and Context Snapshot (codec 2)

- `mappingProvenance`: `profileID`, `profileVersion`, `profileContentHash`, `profileSnapshotJSON` (the Profile's full content at the time), `contextDigest`, `appliedAt`. Later changes to the Mapping Book never reinterpret existing Datasets.
- `effectiveContextSnapshot`: `workflowID`, `conditions` (condition name → `{value, origin}`, where `origin` is `rule`, `manual`, `fallback` or `unknown`), `effectiveChannels` (list of `{id, role?}`, nullable), `deviceScope` (`channelScoped` or `singleDevice`).

## 5. Version Rules

- `codecVersion` is the format version. Current: **1** = read faithfully, unmapped (old tables kept for read-only compatibility, original units); **2** = mapped, canonical units, with semantics. The program reads each version separately; codec 2 cannot be read through the old original-unit interface.
- **Changes that require a version bump**: file names, field names, field types, required/nullable, value encoding, the meaning of an existing value in units or the vocabulary, and loosening or tightening the valid-combination rules. On a version bump, reading of the old version stays available and stored Datasets are not rewritten.
- **Changes that do not bump the version**: adding values to the vocabulary (a new physical quantity, a new unit, a new `loaderFormat`, a new diagnostic code) while the meaning and encoding of existing values stay the same. Reading rejects unknown values, so an old app version cannot read a Dataset that uses a new value; this is intentional (a V2 Library is used only with the current app version, see 03 "Operating Assumptions"). Stored values are never renamed or deleted.
- **New file format**: add only an adapter (a new `loaderFormat` value is a vocabulary addition) and a mapping Profile; the standard format does not change.

## 6. Machine Checks

`Tests/SpinLabAppTests/Assets/MeasurementTableFormatFreezeTests.swift` encodes fixed samples for every codec version that is written and compares them field by field with the records in the repository at `Tests/SpinLabAppTests/TestData/MeasurementTableFormat/codec-<N>/` (JSON compared as data, `values.bin` compared byte by byte), and confirms that every record can still be read and re-encodes unchanged after reading. `vocabulary.json` records every enum string that appears in the format (loaderFormat, physical quantities, units, roles, components, bases, origins, harmonic kinds, device scopes, condition origins): every value in code must be recorded, and every recorded value must still be readable. Records of existing versions are never rewritten, and the vocabulary only grows; a version bump only adds a new record. Where they run: the tests run in the local full run (`./scripts/run_full_tests.sh`); GitHub's Controls Contract Guard runs "Table format records are never rewritten" (`scripts/check_table_format_record.py`, compared with the parent commit).
