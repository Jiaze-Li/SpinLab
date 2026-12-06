# Task 11 P3 — AHE evidence record

Read-only review of local records; derived tests run only in temporary isolated synthetic Libraries. Aggregates only: no experiment files, sample names, or private paths. The real Library and Rules Book were not written.

Sources of each statement: **user** (Jack's convention), **file** (declared by the file), **audit** (checked against local records), **manual** (vendor document).

## Q6b — bridge resistance role in AHE DAT

Confirmed by Jack (2026-12-06): for AHE `.dat` measurements, `Bridge N Resistance (Ohms)` bound to the confirmed owning Sample/channel is transverse `Rxy` (**user**). This confirmation is scoped to AHE `.dat` only and does not extend to `.lvm`, other workflows, or unconfirmed channel ownership.

## Q7 & instrument mode / units

Reuses #280 PPMS MultiVu Resistivity Option 2.1 evidence (**file**, **manual** 1076-100 §2.2.4): all 65 `[Header]`+`[Data]` AHE `.dat` entries declare `BYAPP, Resistivity, 2.1, 1.0` (2 additional `.dat` entries are headerless CSVs with the same 41 column names, accepted by `PPMSDATLoader` fallback). Magnetic field sweep is `Magnetic Field (Oe)` (source `Oe`, canonical `T` once via `WorkbenchMagneticFieldUnitConverter`), bridge resistance is `Bridge {N} Resistance (Ohms)` (source `ohm`, canonical `ohm`, harmonic `dc`), and per-bridge `Bridge {N} Excitation (uA)` is kept row-scoped as DC magnitude.

## Naming, ownership & layout coverage

Read-only audit of all 71 local AHE sidecar entries (67 `.dat`, 4 `.lvm`):

- **`.dat` (67 entries / 24 distinct file contents)**:
  - **65 entries (22 distinct contents)**: 41-column `[Header]`+`[Data]` PPMS Resistivity 2.1 layout; **2 entries (2 distinct contents)**: headerless 41-column CSV with identical column names. All 49 distinct column names observed across `Ohm` (51 entries) and `Ohm-m` (14 entries) auxiliary variants are covered by the shared `ppms_resistivity_dat` layout in `measurement_mappings.default.json`.
  - **Channel naming**: 8 entries use `chN_` filename tokens, 59 do not; 0 entries use `CN_`; all 67 sidecars carry explicit confirmed `channels` lists. 14 entries carry `Rxy` in the filename; 0 carry conflicting tokens (`2w`, `3w`, `2ω`, `3ω`, `Rxx`).
  - **66 eligible curves (4,914 paired points)**: valid for `ahe_ppms_resistivity@1`.
  - **1 refused by design (remains Source-only)**: empty confirmed bridge (`missing_required_signal`).
- **`.lvm` (4 entries, Q9)**: outside enabled mappings; remain Source-only with no new LVM mapping or consumer.

## Isolated real-copy V1 vs V2 comparison (2026-12-06)

All 67 real AHE `.dat` records were copied into a temporary isolated V2 Library with `measurement_mappings.default.json`, ingested, standardized, and run through both the V2 semantic pipeline (`IngestAHESelectionsUseCase` via `ResolvedMeasurement`) and the V1 raw path pipeline (`IngestAHESelectionsUseCase` via `PPMSDATLoader`), followed by `AHEBackgroundCorrectionUseCase` and `ExtractAHEMetricsUseCase`:

| Input | Outcome |
|---|---|
| 66 eligible `.dat` curves (4,914 points) | Stored Source bytes bit-identical; V2 `(x, y)` pairs, ordinary-Hall background-corrected curves, `Hc`, and `R_AHE` **bit-for-bit identical** (`bitPattern` equality) to V1 |
| 1 `.dat` with empty confirmed bridge | Refused at standardization (`missing_required_signal`), Source-only |

## Configuration & RT invariance

- `measurement_mappings.default.json` adds `ahe_ppms_resistivity@1` referencing `ppms_resistivity_dat@1` without modifying `ppms_resistivity_dat` or either RT profile.
- `RTDefaultMappingTests` verifies unchanged expanded hashes for `rt_ppms_resistivity@2` (`064166f1f8954ddc53978aed619b275175cea99cfc7aed8145478b18f91c290a`) and `rt_zurich_lvm@1` (`3a59f4674cdc2e6e763cd848fc4f91411b34dd39a29ba6d57a58528f91d8dd46`).
