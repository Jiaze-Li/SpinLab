# Web Library

How the static Web Library is built, published and edited. Which repository owns what is in [ECOSYSTEM.md](ECOSYSTEM.md); phone write-backs (new samples, growth, results, notes, photos) are in [PHONE_WRITEBACK_CONTRACT.md](PHONE_WRITEBACK_CONTRACT.md).

## Source Of Truth

- Web Library UI source lives in `Resources/WebLibraryTemplate/` (and is packaged into `SpinLab.app/Contents/Resources/Publish/WebLibraryTemplate/` when building the desktop app).
- Generated output lives in `<web_repo>/public/` (inside the local `SpinLab-Web-Library` repository configured in SpinLab). It is disposable: it may be replaced on every publish, manual edits there are lost, and it is never the source of truth.

## Where the web library repo lives

- The web repository location is a user-configured setting in SpinLab (`LibrarySettings.webLibraryRepoPath`, stored in `library_settings.json`), visible and editable on the **Publish** page via `"Choose Web Repository..."`.
- Scripts never probe sibling folders (`../SpinLab-Web-Library`); when run from SpinLab, the app passes the configured repository path explicitly, and when run standalone from the command line, `--web-repo` (or `SPINLAB_WEB_LIBRARY_DIR`) and `--library-root` (or `SPINLAB_LIBRARY_ROOT`) must be provided explicitly.

## Editing Rule

- To change Web Library UI, edit `Resources/WebLibraryTemplate/`
- Do not manually edit `<web_repo>/public/app.js` or `styles.css` as the primary fix
- Rebuild the desktop app from `main` (`./scripts/build_desktop_app.sh debug`; other checkouts build isolated and do not install) so `SpinLab.app/Contents/Resources/Publish/` carries the updated templates and scripts, or pass explicit paths to `./scripts/publish_web_library.sh`:

  ```bash
  ./scripts/publish_web_library.sh --library-root <library_path> --web-repo <web_repo_path>
  ```

## Publishing

- Publishing is started, configured, and shown in the app's **Publish** area (sidebar, next to Inbox / Library / Workbench). Library has no publish button or status.
- `PublishFeatureStore` (`Publish/`) owns publishing: its one entry (`publishWebLibrary`) validates the selected Library and configured Web Repository, then runs `scripts/publish_web_library.sh` from the app's bundled `Contents/Resources/Publish/` directory through `WebLibraryPublishRun` (the Growth projection, then `WebLibraryPublishService`; one publish at a time per Mac, also used by the background phone collector while the app is closed); the manual button and the automatic publish (`WebLibraryAutoPublisher`) after a Library / Rules Book change both use it. Status is memory only. `SpinLabAppState` only creates the store, supplies the selected Library and Web Repository closures, and forwards "Library changed" / "Rules section saved".
- Publish displays the selected Library path, the configured Web Repository path, the bundled script/template version (`AppVersion.current` + short SHA-1 fingerprint), and the last run's outcome, stage, and timestamp.
- "Pushed to GitHub" is the most the app can know. Whether Cloudflare finished deploying is never checked and is shown as not verified.
- The script runs: export → validate → real page check in headless Chrome → change check → git commit/push. Both the Library (`SPINLAB_LIBRARY_ROOT` / `--library-root`) and the Web Repository (`SPINLAB_WEB_LIBRARY_DIR` / `--web-repo`) come from SpinLab settings and have no default fallback; if either is unset, missing on disk, or (for the Web Repository) not a Git repository, publishing refuses to start at the launch stage and explains why.
- The page check (`scripts/check_web_library_page.py`) opens the exported page and asserts the grouped sample list, the Synced time, the New sample entry and Compare mode. Without Chrome it prints `NOT RUN` (exit 3), never PASS, and publishing continues. If it fails the script stops before git.

## Script Extension Rule

- Template scripts must not replace a function that another file (or an earlier part of the file) declared. `app.js` exposes `registerFeature()` and calls registered features through hooks (`renderSampleList`, `renderChartsNav`, `stepSelectedSample`, `renderMetadataPanel`, `renderMetadata`, `attachEvents`, `reRender`); `compare.js` registers its versions. Add a new hook in `app.js` when a feature needs to extend another function.
- `validate_web_library.py` fails when it finds such a reassignment.
- Script and stylesheet addresses carry `?v=<content hash>` (from `__ASSET_VERSION__`) and `_headers` sets `Cache-Control: no-cache`; the validator checks both. Keep them when changing the publish flow.
- Open phone pages follow publishes: about once a minute while in front, and when they come back to the front, `mobile-store.js` compares its own `?v=` hash with the one in the live page and reloads the page when it changed, never while the person is typing, has typed in the last 2 minutes or a photo is still uploading. The index page reloads its data when the Synced time changes; the New sample and Growth pages re-read their submission states at each check.
- A web change is only accepted with a real headless-Chrome run of the page check, not just the static validator.

## Exporting by hand

The app's Publish area is the normal way. From the command line, with both paths given explicitly:

```bash
python3 scripts/export_static_library.py --library-root <library_root> --output-dir <web_repo>/public
python3 scripts/validate_web_library.py --output-dir <web_repo>/public
```

- `scripts/publish_web_library.sh` runs export and validation itself before it commits or pushes the web repo. Do not commit or push a web export until the validator passes.
- The exporter may replace files inside `--output-dir`, but must not delete or modify anything outside it.
- Cloudflare Pages deploys from the web repo's `public/`. Cloudflare Access uses One-time PIN login; keep the browser session for 30 days to stay signed in.
- `./scripts/check_required_actions.sh` says whether a change needs a desktop rebuild, a web publish, or nothing.

## Design principles

These principles govern the SpinLab Web Library UI (`Resources/WebLibraryTemplate/`). Check every change to this UI against them before merging.

### 1. Product identity

SpinLab Web Library is a scientific sample library, not a dashboard or figure gallery.

### 2. Three-panel responsibility

- **Left**: Which sample?
- **Center**: What charts belong to it?
- **Right**: What is it? (metadata + note)

### 3. One fact, one place

Do not repeat the same information across panels.

### 4. Reduce visual noise, not information

Preserve useful scientific information; simplify presentation instead.

### 5. Typography

- One font family across the entire published site.
- No monospace font.
- Minimum readable font size: 12px (CSS pixels).
- Use tabular numerals when useful.

### 6. Color

- Primary readable information uses high-contrast text.
- Gray is reserved for genuinely secondary, contextual, timestamp, hint, or note-like information.
- Do not use gray simply to create hierarchy.

### 7. Search

- Only one search box, located in the Samples panel.
- It remains the existing global sample/metadata/numeric-tag search.

### 8. Header

- Keep only global library identity and useful global counts.
- Do not duplicate search, sample metadata, schema, or routine OK-state information there.
- Warnings/errors should appear only when actionable.

### 9. Metadata

- Right panel is the canonical home for sample metadata, numeric tags, and notes.
- Present metadata as clean label/value rows rather than many small cards.
- Do not repeat metadata already visible elsewhere unless required for identification.

### 10. Charts

- Center panel is permanently the chart workspace.
- No Charts/Notes tabs.
- Notes belong in Metadata.
- Keep chart controls quiet and subordinate to the chart itself.

### 11. Consistency

Use one spacing scale, one border language, one radius system, one button language,
and one label/value component system.

## Sample Notes

- Notes are sample-scoped plain text, edited from the detail panel and rendered with escaping.
- A note edited on the web is a `noteSet` operation in the phone write-back queue (`POST /api/ops`); the desktop applies it to the Sample's `notes` in `sample.json`, and the exporter publishes `notes` and `notesHash` in `library.json`. Contract: [PHONE_WRITEBACK_CONTRACT.md](PHONE_WRITEBACK_CONTRACT.md).
- The queue lives in the same Pages app as the site (same origin) and relies on the site's Cloudflare Access protection.
- Notes kept in the old Cloudflare D1 `sample_notes` table are moved into `sample.json` by `scripts/migrate_d1_sample_notes.py`, which never changes the D1 rows.
