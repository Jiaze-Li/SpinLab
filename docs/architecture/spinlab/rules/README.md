# Measurement Mapping Book — Default (RT + AHE)

`measurement_mappings.default.json` is the reviewable default for the RT (PPMS Resistivity `.dat`, lock-in `.lvm`) and AHE (PPMS Resistivity `.dat`) workflows. The app never installs or ships it silently: the active Rules Book is the only authority.

## Install (needs the owner's authorization for a real Rules Book)

1. Update the app first. A version without layout support rejects `schemaVersion` 2 as a corrupt book and maps nothing.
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
