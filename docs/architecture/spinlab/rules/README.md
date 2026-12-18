# Measurement Mapping Book — Default (RT + AHE + 3ω)

`measurement_mappings.default.json` is the reviewable default for the RT (PPMS Resistivity `.dat`, lock-in `.lvm`), AHE (PPMS Resistivity `.dat`) and 3ω (`3w`: Zurich `.lvm` with the 1st lock-in = 1ω and the 2nd = 3ω, or the SR830 `.csv`) workflows. The app never installs or ships it silently: the active Rules Book is the only authority.

## Install (needs the owner's authorization for a real Rules Book)

1. Update the app first. A version without layout support rejects `schemaVersion` 2 as a corrupt book and maps nothing. The 3ω profiles use fields that earlier builds do not know (`sliceBy`, `instrumentTemplate`, `harmonicFromColumn`, `explicitOnly`): an older app treats a book that contains them as corrupt as a whole, so RT and AHE stop standardizing too. Install the book only after updating.
2. Close SpinLab. If the Rules Book folder already holds `measurement_mappings.json`, copy it aside first (backup for rollback).
3. Copy `measurement_mappings.default.json` into the Rules Book folder as `measurement_mappings.json`. If a book with other profiles (e.g. an existing RT-only book) already exists, merge or replace carefully: keep one file, `schemaVersion` 2, keep `layouts` (`ppms_resistivity_dat`), keep the existing RT profiles unchanged, add `ahe_ppms_resistivity`, and preserve any other custom profiles.
4. Open SpinLab. The book is read at each standardization, so a later edit applies to the next one without a restart.

## Without a usable book

Enabled workflow table files imported into a standard (V2) Library are stored as Sources, and no Dataset is made. The Library and Inbox say why and what to do next; after the book is installed, use **Standardize again**. Nothing falls back to the version 1 reader. Unmapped workflows and V1 Libraries are not affected.

## Versions and upgrades

- A profile's `version` must rise whenever its expanded content changes, including through a change of the layout it references (raise the layout `version` and the pinned reference).
- Datasets keep the profile snapshot they were made with. Editing the book never reinterprets them; use **Correct scientific info** on the Dataset.
- `RTDefaultMappingTests` pins the shipped `id@version` and content hash (including unchanged RT hashes).

## Roll back

Restore the copied-aside `measurement_mappings.json` (or remove `measurement_mappings.json`). Existing Datasets stay readable. An older app version cannot read a `schemaVersion` 2 book; give it the previous file.

## 3ω notes

- `threeomega_csv_sr830` version 3 accepts the optional timing column `range_wait_s` as auxiliary. Both full CSV layouts use the same signals and slice keys. Install the updated profile in the active book before standardizing these files. Keep local customizations. Unknown columns still require review.
- `threeomega_csv_sr830` version 4 also accepts a CSV that recorded only one harmonic on its lock-ins, such as a single SR830 on 3ω: it requires a transverse in-phase voltage of any harmonic instead of the 1ω one. Every column it reads still needs values. The analysis reads the nω curve of such a Dataset and leaves every 1ω result (R(1ω), R_AHE(1ω), Hc(1ω), α/β) missing, with a warning. To give Datasets to files stored as Sources before, install version 4 in the active book, then use **Standardize again** on those Sources.

- `threeomega_zurich_lvm_1omega_only` is `explicitOnly`: automatic selection never picks it; it applies only to a Source whose own context records it (`standardization.disposition` = `profile:threeomega_zurich_lvm_1omega_only`). A Source recorded as `declined` is never standardized, and no later attempt (Standardize again, a Book update, a correction) may use another profile.
- `threeomega_csv_sr830` cuts one CSV into one Dataset per combination of `sliceBy` columns; a run must be contiguous, at least 5 rows and a real field sweep, otherwise the whole file stays a Source.
- Every 3ω Dataset carries the excitation current. The CSV records it; for LVM the profile computes it as 1ω voltage / Hall resistance (`derivedColumns`) and refuses a file whose rows do not give one current within rounding. No typed `current` condition is needed.
- The LVM `Theta` columns are kept unmapped until their unit is confirmed on a real file.
