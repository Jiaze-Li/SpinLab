# Measurement Mapping Book — RT default

`measurement_mappings.rt.json` is the reviewable default for the RT workflow (PPMS Resistivity `.dat`, lock-in `.lvm`). The app never installs or ships it silently: the active Rules Book is the only authority.

## Install (needs the owner's authorization for a real Rules Book)

1. Update the app first. A version without layout support rejects `schemaVersion` 2 as a corrupt book and maps nothing.
2. Close SpinLab. If the Rules Book folder already holds `measurement_mappings.json`, copy it aside first.
3. Copy `measurement_mappings.rt.json` into the Rules Book folder as `measurement_mappings.json`. If a book with other profiles already exists, merge: keep one file, `schemaVersion` 2, and add the `layouts` entry and the two RT profiles.
4. Open SpinLab. The book is read at each standardization, so a later edit applies to the next one without a restart.

## Without a usable book

RT table files imported into a standard (V2) Library are stored as Sources, and no Dataset is made. The Library and Inbox say why and what to do next; after the book is installed, use **Standardize again**. Nothing falls back to the version 1 reader. Other workflows and V1 Libraries are not affected.

## Versions and upgrades

- A profile's `version` must rise whenever its expanded content changes, including through a change of the layout it references (raise the layout `version` and the pinned reference).
- Datasets keep the profile snapshot they were made with. Editing the book never reinterprets them; use **Correct scientific info** on the Dataset.
- `RTDefaultMappingTests` pins the shipped `id@version` and content hash.

## Roll back

Restore the copied-aside file (or remove `measurement_mappings.json`). Existing Datasets stay readable. An older app version cannot read a `schemaVersion` 2 book; give it the previous file.
