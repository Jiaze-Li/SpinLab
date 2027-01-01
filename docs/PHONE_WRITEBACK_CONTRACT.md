# Phone Write-Back Contract

This document defines the contract for phone writes from the published Web Library (`SpinLab-Web-Library`) back into the desktop `SpinLab` application: new samples, growth, Sample Results, notes, photos and stars. SpinLab owns the canonical field definitions, required-field rules, desktop ingestion semantics, and Cloudflare Pages Functions backend source (`Resources/WebLibraryBackend/`). The private `SpinLab-Web-Library` repository keeps `wrangler.toml` and deploys the backend and generated static site on Cloudflare Pages.

## 1. Operation Queue

Every phone write goes through one queue: `POST /api/ops` on `SpinLab-Web-Library` stores an
operation envelope (`operation_id`, `kind`, `schema_version`, `target_library_id`, `target`, `baseline`,
`payload`, `operation_hash` = JCS SHA-256; built by `Resources/WebLibraryTemplate/mobile-store.js`). The page
reads each operation's state with `GET /api/ops/status`. Desktop reads `GET /api/desktop/ops`, applies each operation
through `PhoneSamplePickup.pickUpOperations` (one switch on `kind`, one outcome type, one place that
records the outcome in `_spinlab/phone_ops_log.json` and ACKs it with `POST /api/desktop/ops/ack`).

| `kind` | Desktop applier | Formal write path |
| --- | --- | --- |
| `newSample`, `addLayer`, `editGrowth` | `PhoneGrowthApplier` (or New Sample create) | Growth / Sample services |
| `resultSet` | `PhoneResultApplier` | Sample Result service |
| `noteSet` | `PhoneNoteApplier` | `LibraryNoteService.setNote` (Sample `notes` in `sample.json`) |
| `starSet` | `PhoneStarApplier` | `starred`, `paused`, `needAngles` in `sample.json`, written only here |
| `researchPlanSet` | `ResearchPlanStore` | Append Markdown in `records/research-plan/` under the V2 Library lease |
| `attachmentAdd` | `PhoneAttachmentApplier` | `SampleAttachmentService.add` (same as Desktop Add Photos) |

Outcomes: `applied` (filed), `held` (visible on Desktop until confirmed, restored or discarded),
`rejected` (can never be filed; reason sent back), `failed` (retried next pickup, nothing ACKed). An
unknown `kind` is held, never skipped.

A plan operation carries an empty target, `baseline.revision` as a decimal string (0 for the first edit) and `payload.markdown` as nonempty text up to 12 KiB UTF-8. The desktop rejects stale edits, replays identical deliveries and uses the shared journal. The browser reads the latest applied version for the target Library from `GET /api/research-plan?library=…`. D1 keeps this copy across retention and can compact older applied text. Pending and rejected operations follow the existing queue policy.

### Who collects on the Mac

One entry collects everything waiting (both queues) into one Library: `PhoneIntakeRun`. Two callers use it, and
only one of them writes at a time, because each must hold the Library's write lease (`LibraryWriteLease`):

- **The app window**, while it has the Library open: at launch, every 30 seconds while in front, about every
  2 minutes otherwise, and on the manual refresh. Held submissions are confirmed or discarded only here.
- **The background collector**, while the app is closed: `SpinLab --background-intake run`, started about once a
  minute by the per-user launchd agent `com.spinlab.background-intake`. It looks at the queues without the lease,
  takes the lease (as `background`) only when something waits that it can apply, and gives it back before it
  publishes. An app opening during such a run waits for it (up to 15 seconds) instead of opening read-only. When
  anything other than a plan edit was applied it publishes the web library through `WebLibraryPublishRun`, the same entry as the app's
  Publish; a failed publish is retried after 10 minutes. The same run also publishes every other Library or Rules
  Book change, which needs no phone token, and before that moves new measurement folders on when the
  [measurement relay](architecture/inbox/AGENT_CLI.md#measurement-relay-relay) is switched on ([Automatic publish](WEB_LIBRARY.md#automatic-publish)). Its last run is recorded in
  `background_intake.json` in the app's Application Support folder (`--background-intake status` prints it),
  failures also in `app_events.log`, and its output in `~/Library/Logs/SpinLab/background-intake.log`.

`scripts/build_desktop_app.sh` installs or updates the agent whenever it installs the app into `/Applications`,
so the collector always runs the installed version; there is nothing to start or update separately.
The new app is assembled and signed in a hidden folder beside the installed one and then renamed into place, so a
collector started during an installation never runs a half-built app; a failed installation leaves the earlier app.
`scripts/background_intake.sh status` shows it, and `scripts/background_intake.sh uninstall` removes it
(installing the app again puts it back). Only one web library publish runs on the Mac at a time
(`web-library-publish.lock` beside the Library locks).

The phone page shows each operation as received by the cloud (`accepted`), saved in SpinLab (`applied`, with the
receipt's `applied_at`), and on the web page once the published `data/export_report.json` has an `exportedAt`
at or after that time (`mobile-store.js` records it as `published_at`). The Results, Note and Photos sections keep
checking a saved operation for that (`needsPolling`) for up to 30 minutes after it was saved; the values on the page
follow the next Synced time.

## 2. Ownership Matrix

| Layer / File | Repository | Role & Responsibility |
| --- | --- | --- |
| `Sources/SpinLabApp/config/new_sample_form_schema.json` | `SpinLab` | Single source of truth for required keys, numeric growth field keys/tags/units, and RHEED field keys/metadata keys. Bundled into `SpinLab.app` (`SpinLab_SpinLabApp.bundle` and `Contents/Resources/Publish/config/`). |
| `scripts/export_static_library.py` (`build_new_sample_form`) | `SpinLab` | Combines `new_sample_form_schema.json` with Rules Book option lists (`labs`, `growthMaterials`, `batchPrefixes`, `substrate.{treatments,defaultTreatment,materials,orientations}`) into `<web_repo>/public/data/new_sample_form.json`. |
| `Resources/WebLibraryTemplate/new-sample.js`, `growth.js` | `SpinLab` | Render the phone forms from `data/new_sample_form.json`, collect raw user entries (no unit conversions) and submit `newSample`, `addLayer` and `editGrowth` operations. |
| `Resources/WebLibraryTemplate/app-notes-report.js` | `SpinLab` | Edits a Sample's note and submits it as a `noteSet` operation. |
| `Resources/WebLibraryBackend/functions/api/ops.js` and `Resources/WebLibraryBackend/functions/api/desktop/ops*.js` (Cloudflare D1) | `SpinLab` | The operation queue above; the legacy `functions/api/samples.js` queue (§6). `wrangler.toml` stays in private `SpinLab-Web-Library`. |
| `Sources/SpinLabApp/Library/Logic/NewSampleFields.swift` | `SpinLab` | Decodes New Sample fields, validates required fields and substrate choices, attaches units via `NumericFieldText`, and produces `CreateNativeSampleDraft`s. |
| `Sources/SpinLabApp/Library/Phone/PhoneSamplePickup.swift` | `SpinLab` | Picks up operations with the Cloudflare Access service token (`KeychainPhoneAccessTokenStore`, read only through the `security` tool: a direct Keychain read asks for the login password after every rebuild), applies them, creates native samples atomically with deterministic `smp_<submission_id>` UIDs, and drains the legacy queue. |

## 3. New Sample Fields

The `payload` of a contract-1 `newSample` operation (and the `fields` of a legacy `/api/samples` submission) is the object below. All three SpinLab layers (`new_sample_form_schema.json`, `new-sample.js`, `NewSampleFields.swift`) must agree on the exact field names and types:

### Required Text Fields (`schema.required`)
| Key | Type | Description |
| --- | --- | --- |
| `batch` | `String` | Batch identifier (e.g. `PN117`). Required. |
| `growthMaterial` | `String` | Growth material from Rules Book `growthMaterialOptions`. Required. |
| `substrateMaterial` | `String` | First substrate material from Rules Book `substrate.materials`. Required. |
| `substrateOrientation` | `String` | First substrate orientation from Rules Book `substrate.orientations`. Required. |

### Optional Text, Boolean & Structural Fields
| Key | Type | Description |
| --- | --- | --- |
| `date` | `String` | Growth date (`YYYY-MM-DD`, empty string if omitted). |
| `lab` | `String` | Lab name from Rules Book `labOptions` (empty string if omitted). |
| `substrateTreatment` | `String` | First substrate treatment (empty string uses `defaultTreatment`). |
| `extraSubstrates` | `[{ treatment, material, orientation }]` | Optional additional substrates grown in the same batch; each becomes a sample with UID `smp_<submission_id>-2`, `-3`, etc. |
| `hasAttenuator` | `Bool` | Whether the attenuator is in the beam path (`metadata["attenuator"] = "yes"` when true). |
| `purpose` | `String` | Sample purpose text (`metadata["purpose"]`). |
| `note` | `String` | Sample creation note (`metadata["note"]`). |
| `rheed` | `Object` | Nested RHEED numeric values keyed by `schema.rheedFields` (see below). |

### Numeric Growth Fields (`schema.numberFields`)
Optional `Double` values on the top-level `fields` object:
| Key | Registry Tag (`tag`) | Unit (`unit`) |
| --- | --- | --- |
| `temperature` | `温度` | `°C` |
| `pressure` | `氧压` | `mT` |
| `sampleHeight` | `样品高度` | `mm` |
| `frontEnergy` | `镜前能量` | `mJ` |
| `laserVoltage` | `激光器电压` | `kV` |
| `laserOutputEnergy` | `激光器输出能量` | `mJ` |
| `prePulseCount` | `预打次数` | `` |
| `growthPulseCount` | `生长次数` | `` |
| `frequency` | `频率` | `Hz` |

### RHEED Fields (`schema.rheedFields`)
Optional `Double` values inside `fields.rheed`:
| Key | Metadata Key (`metadataKey`) | Label |
| --- | --- | --- |
| `grid` | `RHEED Grid` | `Grid` |
| `focus` | `RHEED Focus` | `Focus` |
| `x1` | `RHEED X1` | `X1` |
| `y1` | `RHEED Y1` | `Y1` |
| `y2` | `RHEED Y2` | `Y2` |
| `x2` | `RHEED X2` | `X2` |

## 4. Growth Operations (contract 2)

When `new_sample_form.json` has `growthContract: 2`, the form is driven by `growthForms` (Tag IDs, English labels, units; one entry per Growth Type), and the payload carries `kind` and `growthContract: 2`:

| `kind` | Meaning | `target` / `baseline` |
|---|---|---|
| `newSample` | New Sample(s) plus their first Growth, written as one recoverable step. | `batch_id` |
| `addLayer` | One new Growth for the chosen existing Samples of a Batch. | `batch_id`; `observed_tail` |
| `editGrowth` | Correct one existing Growth (parameters / participants), carrying the fingerprint it was based on. | `batch_id`, `growth_id`; `based_on_fingerprint` |

Growth parameters are sent by Tag ID. The page also fills `growthMaterial`, `substrateMaterial` and `substrateOrientation` with compatibility values for the cloud queue's legacy checks; the desktop ignores them for Growth. The desktop re-validates every submission. A repeated submission is a no-op. An uncertain order, a stale edit, a changed participant set or an invalid target is held until the user confirms or discards it on the desktop. Contract-1 submissions are unchanged.

## 5. Notes and Photos

- **Notes (`noteSet`)**: `target.sample_uid`; `baseline.expected_notes_hash` (the `notesHash` the page showed) and `publish_version`; `payload.note_text`. The desktop writes the Sample's `notes` in `sample.json`; the exporter publishes `notes` and `notesHash` in `library.json`. The templates never call the retired `/api/note` endpoint.
- **Sample flags (`starSet`)**: `target.sample_uid`; `baseline` is empty; `payload` carries 1–3 boolean keys from `starred`, `paused`, and `needAngles`. Each key updates independently (`true` stores `true`, `false` clears to `nil`, omitted keys stay unchanged). The last one wins. The cloud takes it only from the signed-in same-origin page (`isBrowserSessionRequest`), so flags are always the researcher's own. The exporter publishes active flags in `library.json` and `raw-plots/overview.json`.
- **Photos (`attachmentAdd`)**: the phone uploads the bytes first with
`PUT /api/ops/attachment?operation_id=&sha256=&byte_size=` (kept as sent, JPEG/PNG/HEIC, at most 50 MB),
then submits the operation; the cloud accepts it only when the upload is there. Desktop downloads with
`GET /api/desktop/ops/attachment`, checks size and sha256, files the photo, then ACKs. The cloud deletes
the bytes only after an `applied`, `rejected` or `discarded` ACK. Payload: `target.sample_uid`;
`payload.sha256`, `payload.byte_size`, `payload.original_filename`, optional `caption`, `taken_at`.

## 6. Legacy New Sample Queue (`/api/samples`)

The older path, kept so nothing sent by an old cached phone page is lost; it is retired once its queue is empty. Desktop drains it on every pickup through `GET /api/desktop/samples` (falling back to `GET /api/samples`) and marks a submission received with `PUT` on the same path only after it has durably created every substrate draft of that submission. The pending-samples list on the web reads `GET /api/ops/pending-samples`, falling back to `GET /api/samples`.

- **`POST /api/samples`**: `{ "submission_id": "<uuid-or-32-hex>", "fields": { ... } }` (fields as in §3). The server checks that `submission_id` is non-empty, `fields` is an object and every key in `REQUIRED_TEXT_FIELDS` (`batch`, `growthMaterial`, `substrateMaterial`, `substrateOrientation`) is a non-empty string. `submission_id` is the primary key of `pending_samples`, so resending it never duplicates samples.
- **`GET /api/samples`**: `{ "submissions": [ { "submission_id": "...", "fields": { ... } }, ... ] }` for all rows with `received_at IS NULL`.
- **`PUT /api/samples`**: `{ "submission_id": "<id>" }` sets `received_at`.

## 7. Backend Deploy and Rollback Order

`Resources/WebLibraryBackend/` contains the Cloudflare Pages Functions (`functions/`), D1 migrations (`migrations/`), and Node unit tests (`tests/`). Run the backend tests locally with:

```bash
node --test Resources/WebLibraryBackend/tests/*.test.mjs
```

`wrangler.toml` contains deployment resource identifiers and stays in the private `SpinLab-Web-Library` repository. When deploying backend updates to Cloudflare Pages:

1. **Desktop authentication (fail-closed, required before deploy).** `/api/desktop/*` and `PUT /api/samples` return `503` without configuration. Configure at least one of:
   - Cloudflare Access JWT verification: `CF_ACCESS_AUD` and `CF_ACCESS_TEAM_DOMAIN` (optionally `DESKTOP_SERVICE_CLIENT_IDS`).
   - Service Token verification: `DESKTOP_SERVICE_CLIENT_IDS` and `DESKTOP_SERVICE_CLIENT_SECRETS`.
2. **Database migrations before template/desktop updates.** Apply D1 migrations (`0003_pending_operations.sql`, `0004_note_write_freeze.sql`, `0005_attachment_uploads.sql`) via `wrangler d1 migrations apply` and deploy the functions **before** publishing matching `WebLibraryTemplate` or desktop updates.
3. **Notes freeze-first cutover.** Default `NOTE_WRITE_FROZEN` is unset. To cut over, set `NOTE_WRITE_FROZEN=true` (and/or `note_write_freeze.frozen = 1` in D1) so `PUT /api/note` returns `410 Gone` while `GET /api/note` remains readable. D1 triggers on `sample_notes` enforce the freeze across all Worker isolates. Export existing notes via Service-Auth-protected `GET /api/desktop/notes-export` (which verifies `rowCount`). Never `DROP TABLE sample_notes`.
4. **Phone photo staging.** Private R2 buckets (Standard storage, public access off, no lifecycle rules) hold staged uploads until Desktop ACKs `applied`, `rejected` or `discarded`. Uploads without an operation are removed after 7 days. `PHOTO_STAGING_CAP_BYTES` (default 8 GB) refuses only new photo uploads (`507 photo_storage_full`); other operation kinds are unaffected. Never drop `attachment_uploads` or empty the bucket while operations are `accepted` or `held`.
5. **Research Plan endpoint.** Serve behind the existing Cloudflare Access email policy. Optional AI drafting uses the Workers AI binding `AI` in `wrangler.toml`; no API key is involved, and removing the binding leaves the manual editor intact.
6. **Rollback.** Never drop `pending_operations`, `sample_notes` or `attachment_uploads`; retain a compatible `/api/desktop/ops` reader or drain pending rows first, and keep `NOTE_WRITE_FROZEN=true` if unified `noteSet` clients are already in use so dual-writing cannot resume.

## 8. Automated Consistency Check

`scripts/tests/test_phone_writeback_contract.py` enforces field parity across:
1. `Sources/SpinLabApp/config/new_sample_form_schema.json`
2. `Sources/SpinLabApp/Library/Logic/NewSampleFields.swift`
3. `Resources/WebLibraryTemplate/new-sample.js`
4. this document (every field key in backticks)

and checks that the templates submit notes as `noteSet` operations. Any field addition, rename, or removal that is not synchronized across the schema, Swift model, phone script and this document fails the test suite.
