# SpinLab Mobile — Unified Write-Back and Durable Field Records (Design)

> **Status:** Design Review Draft (PR #256). No production code, tests, real Library data, or live D1/Cloudflare deployments are modified by this document.
>
> **Confirmed Decisions (Jack, 2026-12-03):**
> 1. The published web interface is positioned as **SpinLab Mobile** (same product, mobile entry).
> 2. Field **Sample Result** manual entry is added on Mobile, sharing the Library Result Catalog and `LibraryResultService`.
> 3. **Notes**' independent D1 data authority (`sample_notes`) is retired in favor of the formal Library `sample.json` authority.
> 4. Field growth/experiment records must never be lost due to network failure, page close/eviction, or delayed desktop ingestion.
> 5. **3-Phase Rollout (confirmed):** Phase 1 (Mobile reliable write-back foundation + New Sample/Growth) → Phase 2 (Mobile Result) → Phase 3 (Notes unified write-back & lossless migration), without merging phases.
> 6. **V1/V2 Scope (confirmed):** Existing New Sample continues to receive data protection; Result / Notes (`resultSet`, `noteSet`) will **not** build a long-term V1 compatibility layer and will align with Task 11 V2 `sampleUID` migration (re-evaluate minimal fallback only if Task 11 is significantly delayed).
> 7. **Access Control (confirmed):** Separate Desktop pickup/ACK onto `/api/desktop/*` with a dedicated Cloudflare Access Service Auth policy.
>
> **Inherited Invariants:** Desktop single writer (`LibraryWriteLease`), Growth C3 (`design-growth-data-contract.md`), Task 4 (`brief-4-parameters.md`), Task 8 (`brief-8-phone-new-sample.md`), `SKELETON.md` K1–K13, and `docs/V5_ROADMAP.md` (coordinate with Task 11 WP8/WP9; do not prematurely switch to V2).
>
> **Unapproved / Pending Authorization:** Concrete D1 schema/endpoint details, IndexedDB/Service Worker mechanics, and Phase 3 real-data Notes migration / production deployments remain subject to design convergence and separate execution/migration authorization.

---

## 1. Evidence Audit & Current Gaps

Direct inspection of `SpinLab` (`main` @ `326a01a3`) and `SpinLab-Web-Library` (`main` @ `2cd2499`) establishes the following facts and gaps:

| Area | Current Implementation | Gap vs Target (C1–C10) |
| --- | --- | --- |
| **Mobile local persistence** | `Resources/WebLibraryTemplate/growth-form.js` `remember()` writes `{ id, kind, batch, at }` (capped at 20 items) to `localStorage["spinlab-growth-submissions"]` *only after* `POST ./api/samples` returns HTTP 200. `new-sample.js` and `growth.js` hold unsent inputs only in DOM state. | Refreshing, closing Safari, iOS tab eviction, or offline navigation loses unsaved inputs. No durable local draft or transactional outbox exists (violates C3). |
| **Cloud queue (`/api/samples`)** | `SpinLab-Web-Library/functions/api/samples.js` + `migrations/0002_pending_samples.sql` (`pending_samples`). `POST` runs `INSERT OR IGNORE` (16 KB limit), requires `REQUIRED_TEXT_FIELDS` (`batch`, `growthMaterial`, `substrateMaterial`, `substrateOrientation`). `GET` returns `received_at IS NULL`. `PUT` sets `received_at`. | (1) Same `submission_id` with *different* payload is silently ignored (`duplicate: true`) instead of flagged as conflict (violates C4). (2) `PUT` only marks `received_at`; no `applied`/`held`/`rejected` receipt exists (violates C5/C6). (3) Growth Contract 2 (`growth.js`) has to send dummy `"-"` values for legacy required fields; stuffing Result/Note into `/api/samples` would worsen this coupling (violates C2). |
| **Mobile status inference** | `growth-form.js` `statusOf()` infers `"In the Library"` vs `"Waiting for SpinLab"` by checking if `library.json`'s `growth.growths` contains `entry.id` in `operationIds`. | Relies on a full desktop re-publish of `library.json`; cannot distinguish cloud-accepted vs desktop-held vs desktop-rejected vs applied (violates C6). |
| **Desktop pickup & Growth** | `Sources/SpinLabApp/Library/PhoneSamplePickup.swift` + `PhoneGrowthSubmission.swift` + `SpinLabAppState+PhoneGrowth.swift`. Desktop authenticates via `KeychainPhoneAccessTokenStore` (`CF-Access-Client-Id` / `CF-Access-Client-Secret`), creates deterministic `smp_<submission_id>` / `operationID`, holds uncertain/stale Growth edits in memory (`heldPhoneSubmissions`), and calls `PUT /api/samples` only after local save succeeds. | Held submissions live only in desktop memory across restarts (re-fetched on next poll) and have no cloud-visible `held` receipt for the phone. Crash after local save but before `PUT /api/samples` is safe for Growth/NewSample (via `operationIds` / `smp_` idempotency), but no equivalent op-idempotency journal exists for Result or Notes (violates C5). |
| **Result projection & write** | `Sources/SpinLabApp/Library/LibraryResultService.swift` owns `_spinlab/result_definitions.json` and `sample.json.results`. `setValue(...)` uses `NSLock` + `LibraryWriteLease`, re-reads disk, checks `expectedCurrent`, and writes atomically. `scripts/export_static_library.py` reads `index/library_index.json` (`builders.py` exports `batches`, `samples`, `filters`, and `growth`), and `setValue` / `updateSample` only invalidate in-memory node cache without rewriting `library_index.json`. | (1) `result_definitions.json` and `sample.results` are not projected to `library.json`, and `library_index.json` can be stale vs `sample.json` on disk. (2) `LibraryResultService.setValue` only checks `disk.deletedAt == nil` when `writeGuard != nil`; callers without `writeGuard` bypass the Trash guard! (violates C7). |
| **Notes split-brain** | Desktop: `LibrarySample.notes` (`sample.json`), `initialDisplayNotes` falls back in memory to `metadata["purpose"]` + `metadata["note"]`; `saveSampleNotes` (`SpinLabAppState+LibraryCoordination.swift`) mutates an in-memory copy and calls `LibraryStore.updateSample`, which neither checks `deletedAt == nil` nor checks a baseline hash. Web/Phone: `app-notes-report.js` calls `GET/PUT ./api/note` using `sample.id` (not `sampleUID`) against D1 `sample_notes` (`migrations/0001_sample_notes.sql`). | Two independent authorities exist (`sample.json.notes` vs D1 `sample_notes`). Phone notes never reach Desktop; Desktop notes never reach Phone; `sample.id` keying risks collision/mismatch in V2 `sampleUID` world; `updateSample` lacks Trash and baseline guards (violates C8). |
| **Access control** | `wrangler.toml` + `functions/api/*.js` sit behind Cloudflare Access; functions do not inspect caller role. | Any authenticated browser session (phone) can call `GET /api/samples` or `PUT /api/samples` and forge a `received` ACK (violates C10). |

---

## 2. Target Architecture & Contracts (C1–C10)

### 2.1 C1 & C2: Unified Mobile Transport, Separate Domain Services

- **Single Product, Shared Identities:** SpinLab Mobile consumes desktop-published projections (`data/library.json`, `data/new_sample_form.json`, and Result Catalog projection) stamped with `library_id` (a stable Library identity stored in `_spinlab/`), `publishVersion`, and `exportedAt`. All targets use canonical IDs: `sampleUID` (`smp_...`), `batchId`, `growthId`, `definitionID` (`rdef_...`). Existing New Sample keeps V1/V2 protection; Result (`resultSet`) and Notes (`noteSet`) target `sampleUID` (coordinating with Task 11 V2 migration rather than building a long-term V1 compatibility layer).
- **Unified Operation Envelope:** All mobile write-back operations (Growth `newSample` / `addLayer` / `editGrowth`, `resultSet`, `noteSet`) share one transport envelope and lifecycle, while routing on the Desktop to their existing domain services:
  - `newSample` / `addLayer` / `editGrowth` → `PhoneGrowthApplier` / `NativeSampleCreationService`
  - `resultSet` → `LibraryResultService.setValue`
  - `noteSet` → dedicated `LibraryNoteService.setNote` (under `LibraryWriteLease`, parallel to `LibraryResultService.setValue`; never raw in-memory `LibraryStore.updateSample`)
- **Full-Semantic Canonical Hashing (RFC 8785 JCS) & Library Binding:** `operation_hash` (replacing payload-only hashing) is computed as `sha256(<RFC 8785 JCS canonical JSON of { schema_version, kind, target_library_id, target, baseline, payload }>)` on Mobile and verified by the Worker using the same JCS canonicalizer (Swift never re-serializes to recompute `operation_hash`). Two operations with identical `payload` but different `kind`, `target_library_id`, `target`, `baseline`, or `schema_version` produce distinct `operation_hash` values, and Desktop refuses/holds any operation whose `target_library_id` does not match the currently open Library.
- **Reject Legacy Schema Stuffing:** New operations (`resultSet`, `noteSet`, and evolved Growth) must **not** be stuffed into legacy `/api/samples` `REQUIRED_TEXT_FIELDS` with `"-"` placeholders. Instead, introduce a clean `/api/ops` endpoint (and `/api/desktop/ops` for Desktop pickup/ACK), keeping `/api/samples` intact for legacy New Sample / Contract-2 Growth clients during the transition window.

```json
{
  "operation_id": "<uuid-v4-or-32-hex>",
  "kind": "newSample | addLayer | editGrowth | resultSet | noteSet",
  "schema_version": 1,
  "target_library_id": "<stable-library-uuid>",
  "target": {
    "sample_uid": "smp_...",
    "batch_id": "PN122",
    "definition_id": "rdef_...",
    "growth_id": "..."
  },
  "baseline": {
    "publish_version": "...",
    "expected_value": 1.23,
    "expected_unit": "mΩ·cm",
    "expected_qualifier": "300 K",
    "expected_notes_hash": "sha256:...",
    "observed_tail": "...",
    "based_on_fingerprint": "..."
  },
  "payload": { },
  "operation_hash": "sha256:<jcs-canonical-digest>",
  "client_created_at": "2026-12-03T10:00:00Z"
}
```

### 2.2 C3: Phone-Side Durable Drafts & Outbox (IndexedDB)

1. **Draft Auto-Save:** Every form page (`new-sample`, `growth`, sample `result` / `note` editor) auto-saves raw user input to an IndexedDB `drafts` store keyed by `(pageKind, targetKey)` on input/change.
2. **Atomic Confirm:** Tapping **Confirm / Submit** executes a single IndexedDB readwrite transaction that:
   - Generates `operation_id` (if not already assigned to this confirmation) and computes canonical `operation_hash` over `{ schema_version, kind, target_library_id, target, baseline, payload }`.
   - Writes the immutable operation record to the IndexedDB `outbox` store with `status = "local_confirmed"`.
   - Clears the corresponding active `draft` entry.
   - *Only after* the IndexedDB transaction commits does the page attempt `POST ./api/ops`.
3. **Minimal App Shell Offline Loading & Lifecycle Resilience:**
   - **Minimal Service Worker + App Shell Cache:** `WebLibraryTemplate` includes a lightweight Service Worker (no heavy PWA framework) that caches the static App Shell (`index.html`, `new-sample.html`, `growth.html`, their JS/CSS, and the latest `data/new_sample_form.json` / `data/library.json` via network-first with cache fallback). If the user opens or refreshes the page while completely offline, the shell still loads, displays `outbox` pending items, restores `drafts`, and allows retrying or exporting JSON.
   - If offline or if `fetch` fails/times out, the `local_confirmed` record remains in IndexedDB `outbox`. Reopening the page or switching tabs immediately shows pending/unsent items with **Retry** and **Export JSON** (rescue) actions.
   - **Consecutive offline edits to the same slot:** If the user edits the same `resultSet` or `noteSet` target again while the earlier `local_confirmed` op has not yet been uploaded, Mobile either prompts to replace/coalesce the un-uploaded `local_confirmed` entry (minting a new `operation_id` against the same snapshot baseline) or warns that submitting two separate ops against the same baseline will cause the second op to be `held` on Desktop.
   - **iOS Safari / PWA Constraints:** Request `navigator.storage.persist()` where supported, handle `QuotaExceededError` / Private Browsing IndexedDB failures with an explicit blocking error banner ("Cannot save locally; export JSON to keep your record")—never claim saved on failure. Note that regular iOS Safari tabs (not added to Home Screen) are subject to 7-day ITP script-storage eviction if unvisited, and clearing Safari website data or losing the physical device before cloud upload cannot be recovered; recommend Home Screen PWA and prompt upload/desktop pickup.

### 2.3 C4: Cloud Durable Receipt, Idempotency & Conflict Detection (`SpinLab-Web-Library`)

Add D1 migration `0003_pending_operations.sql`:
```sql
CREATE TABLE IF NOT EXISTS pending_operations (
  operation_id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  schema_version INTEGER NOT NULL,
  payload_json TEXT NOT NULL,
  operation_hash TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'accepted', -- accepted | applied | held | rejected | discarded
  receipt_json TEXT,                       -- desktop outcome, reason, applied_at, desktop_version
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  acked_at TEXT
);
CREATE INDEX IF NOT EXISTS idx_pending_ops_status ON pending_operations(status, created_at);
```

- **`POST /api/ops` (Phone submit):**
  - Enforces body size limit (e.g., 64 KB; `413 Payload Too Large` on exceed—never truncate silently).
  - Validates `operation_id`, `kind`, `schema_version`, `target_library_id`, and `operation_hash` (Worker canonicalizes `{ schema_version, kind, target_library_id, target, baseline, payload }` with RFC 8785 JCS and verifies exact `sha256` match).
  - If `operation_id` does not exist: inserts with `status = 'accepted'`, returns `201 { operation_id, status: 'accepted', received_at }`.
  - If `operation_id` exists and `operation_hash` matches: returns `200 { operation_id, status, receipt, duplicate: true }` (idempotent retry).
  - If `operation_id` exists and `operation_hash` differs: **refuses overwrite**, returns `409 Conflict` with `{ error: 'operation_id_hash_mismatch', operation_id }`. Mobile marks the local item as conflicted and requires creating a new `operation_id` for any correction.
  - **Permanent Identity Retention:** D1 permanently retains `operation_id + operation_hash + terminal_status` (`applied` / `rejected` / `discarded`) so an old operation can never regain execution eligibility. Once terminal, verbose `payload_json` and diagnostic details in `receipt_json` may optionally be compacted/pruned after a diagnostic retention window, while the compact identity record remains permanent.
- **`GET /api/ops/status?ids=...` (Phone status poll):**
  - Caps `ids` per request (e.g., max 50 IDs; `400` if exceeded) to stay within D1/SQLite bind parameter limits.
  - Returns `{ operations: [ { operation_id, status, receipt, updated_at } ] }` where `receipt` contains only minimal metadata (`reason_code`, `message`, `applied_at`, `desktop_version`—never full note bodies or raw sample values), so Mobile displays true server/desktop state without relying on `library.json` re-publish.

### 2.4 C5 & C6: Desktop Single-Writer Pickup, Crash-Safe Idempotency & Explicit Receipts

1. **Pickup & Validation:** Desktop polls `GET /api/desktop/ops?status=accepted,held` (fetching `held` items ensures held submissions survive Desktop restarts without disappearing from the Desktop confirmation UI). Every operation passes `LibraryWriteLease`, `target_library_id` match against the open Library, layout/schema check, target existence/not-in-Trash check, and baseline check.
2. **Crash-Safe Idempotency (Write-Before-ACK):**
   - Growth/NewSample already record `operationIds` / `smp_<id>` atomically in `batch.json` / `sample.json`.
   - For `resultSet` and `noteSet`, Desktop records `appliedPhoneOps` (with `operation_id`, `applied_at`, and `cloud_acked_at`) **inside `sample.json` itself** so the domain mutation and operation receipt commit atomically in a single `writeJSONChecked` (`rename(2)`), eliminating any two-file crash window. A separate `_spinlab/phone_ops_log.json` is used only for non-sample-scoped or `rejected`/`discarded` outcomes.
   - **Permanent Compact Identity Retention & Path Preservation:** `appliedPhoneOps` (in `sample.json`), `operationIds` (in `batch.json`), `smp_<id>`, and `_spinlab/phone_ops_log.json` (for non-sample-scoped or `rejected`/`discarded` IDs) must **never** be evicted by count (e.g., "last 64") or by time/retention window. Compact operation identity records are retained permanently in the Library so an old operation can never re-execute after any retention period. All `Sample` edit (`updateSample`, `LibrarySampleEditService`), Trash/Restore, Registry sync, and Task 11 V2 migration paths must preserve `appliedPhoneOps` untouched.
   - *Crash scenario:* Desktop writes `sample.json` (with `appliedPhoneOps`), then crashes before `POST /api/desktop/ops/ack`. On restart, Desktop fetches `status=accepted`, sees `operation_id` already in `sample.json.appliedPhoneOps`, skips mutation (never overwriting newer manual edits), and sends the `applied` ACK to D1.
3. **Explicit Outcomes, State Machine & Retention:**
   - Allowed D1 transitions on `POST /api/desktop/ops/ack`: `accepted → applied | held | rejected | discarded`, and `held → applied | discarded`. `applied`, `rejected`, and `discarded` are terminal (re-sending the same terminal ACK is idempotent; terminal → other status is rejected).
   - **Retention:** Unresolved (`accepted`, `held`, `rejected`) records are never auto-deleted in D1 or IndexedDB. Cloud D1 permanently retains `operation_id + operation_hash + terminal_status` (only verbose `payload_json` and diagnostic details in `receipt_json` may optionally be compacted after a retention window once terminal), and Desktop Library permanently retains applied operation IDs. IndexedDB `outbox` may clear applied entries only after confirmed `status === 'applied'`.

### 2.5 C7: Result Write-Back (`LibraryResultService.setValue`)

- **Projection (`scripts/export_static_library.py` & `builders.py`):**
  - Export `_spinlab/result_definitions.json` (`definitions: [{ definitionID, name, unit, qualifier }]`) and each active sample's `results` map directly from disk (`sample.json`, never relying on potentially stale `library_index.json`—or require Desktop to flush/refresh `library_index.json` from disk before running export) into `library.json` along with `exportedAt` / `publishVersion`.
  - Serialize `results[defID].value` with bit-exact IEEE-754 float precision (no rounding/truncation) and normalize empty/missing baseline as `expected_value: null`.
- **Mobile UI:**
  - Displays each Sample's Result slots from the published catalog (name, `@ qualifier`, unit, current value or empty).
  - Validates finite numbers (`Number.isFinite`, rejects `NaN`/`Infinity`, empty input = Clear `newValue: null`).
  - Records `baseline.expected_value` (`Double?`, `null` when empty), `expected_unit`, `expected_qualifier` in the `resultSet` operation.
- **Desktop Apply:**
  - **Required fix in `LibraryResultService.setValue`:** Enforce `disk.deletedAt == nil` (reject `.sampleInTrash`) even when `writeGuard == nil`.
  - Resolve target by `sampleUID` (requiring V2 / issued `sampleUID`; no long-term V1 compatibility layer).
  - Verify `definition` exists and `unit`/`qualifier` match `baseline.expected_unit` / `expected_qualifier`. If changed → `held` (`definitionChanged`, confirmable or discardable on Desktop).
  - Call `LibraryResultService.setValue(sample:definitionID:newValue:expectedCurrent:rootURL:)` (with `appliedPhoneOps` recorded in the same `sample.json` write).
  - If `LibraryResultError.staleValue` → `held` (`staleValue`: shows phone value vs current disk value, user decides on Desktop). Never auto-overwrite by timestamp.
  - Existing Workbench AHE assignment (`writeGuard`) and `LibraryResultService` contracts remain completely unchanged.

### 2.6 C8: Notes Authority Convergence & Lossless Migration

- **Single Authority:** `sample.json.notes` (`String?`) is the sole formal Library authority. `LibrarySample.initialDisplayNotes` continues to bridge legacy `metadata["purpose"]` / `metadata["note"]` in memory until saved. Normalize `\r\n` → `\n` before computing `expected_notes_hash = sha256(normalized(initialDisplayNotes))`.
- **Mobile Read/Write:**
  - `export_static_library.py` projects `notes` (resolved from disk `sample.json` via `initialDisplayNotes`, never stale `library_index.json`) and `notesHash` per sample, keyed by `sampleUID`.
  - Mobile edits submit `noteSet` with `target.sample_uid`, `baseline.expected_notes_hash`, and `payload.note_text` through `/api/ops` → dedicated `LibraryNoteService.setNote` (re-reads `sample.json` under `LibraryWriteLease`, rejects `disk.deletedAt != nil`, verifies `sha256(normalized(disk.initialDisplayNotes)) == baseline.expected_notes_hash`, updates only `disk.notes`, `disk.updatedAt`, and `disk.appliedPhoneOps`).
  - If Desktop `initialDisplayNotes` changed since `baseline.expected_notes_hash` → `held` for human merge/choice on Desktop (both texts preserved verbatim).
- **Lossless Migration Plan (Requires Separate Authorization Before Execution; Freeze-First Order):**
  1. **Freeze `/api/note` Writes First:** Enable a write-freeze on `/api/note` (`PUT /api/note` returns `410 Gone` / read-only maintenance notice) and drain any in-flight browser edits *before* taking the final backup, preventing new Notes from arriving between backup and cutover.
  2. **Final Snapshot Backup:** Export all rows from D1 `sample_notes` to an immutable local JSON backup *after* the freeze is active.
  3. **Row-by-Row Reconciliation:** Match each `sample_notes.sample_id` against Library samples (`sampleUID`, `id`, `legacySampleKey`), comparing normalized `sample_notes.note_text` against normalized `sample.initialDisplayNotes` (not raw `sample.notes` alone, so legacy `metadata["purpose"]`/`metadata["note"]` are never silently shadowed!):
     - *Matched & identical* to normalized `sample.initialDisplayNotes` → no-op.
     - *Matched & `sample.initialDisplayNotes` is empty* → stage import into `sample.json.notes` (via `LibraryWriteLease`).
     - *Matched & local `notes` differs* → **conflict**: do not overwrite; export both local and D1 texts into a review report for Jack to resolve.
     - *Unmatched / unknown `sample_id`* → preserve in orphan quarantine report; never drop.
  4. **Publish & Rollback:** After migration verification, publish updated `WebLibraryTemplate` using `noteSet` via `/api/ops`. Keep historical D1 `sample_notes` table read-only intact for rollback; never `DROP TABLE sample_notes`.

### 2.7 C9: New Sample / Add Layer / Edit Continuity

- Preserve existing `newSample` (`smp_<submission_id>`), `addLayer`, and `editGrowth` semantics and Contract-2 Growth rules.
- Adding a Result or Note to a *not-yet-ingested* `newSample` is **deferred** from Phase 1: Mobile shows `"Pending Desktop Ingestion"` for local/cloud-accepted `newSample` submissions and allows recovering/editing local drafts. If added in a future phase, it must reference the deterministic `smp_<submission_id>` and wait until the sample exists on Desktop (never fuzzy-match by batch/name).

### 2.8 C10: Access Control, Compatibility, Legacy Retirement & Rollback

- **Role Separation at Edge/API:**
  - Cloudflare Access protects the entire Pages site.
  - Raw `CF-Access-Client-Id` header inspection inside Pages Functions is **insufficient** on its own (a browser user could spoof or Access may strip headers). Separate Desktop pickup/ACK onto `/api/desktop/*` (`GET /api/desktop/ops`, `POST /api/desktop/ops/ack`) protected by a dedicated Cloudflare Access **Service Auth** policy (allowing only the Desktop service token, never phone browser sessions), OR cryptographically verify `Cf-Access-Jwt-Assertion` inside the function.
- **Legacy `/api/samples` Security Transition & Retirement:**
  - During Phase 1 rollout, move Desktop `GET`/`PUT /api/samples` behind `/api/desktop/samples` (Service Auth) or enforce `Cf-Access-Jwt-Assertion` on `PUT /api/samples` so phone browser sessions cannot forge `received` ACKs on the legacy queue either.
  - Once all `WebLibraryTemplate` pages use `/api/ops` and `pending_samples` has zero `received_at IS NULL` rows, retire `POST /api/samples` (`410 Gone`) and keep historical rows read-only.
- **Confirmed 3-Phase Rollout:**
  - **Phase 1 — Mobile Reliable Write-Back Foundation:** IndexedDB durable draft/outbox + minimal Service Worker App Shell cache + D1 `pending_operations` + `/api/ops` + `/api/desktop/ops*` + Desktop unified pickup/ACK + New Sample & Growth protection.
  - **Phase 2 — Mobile Result:** Result Catalog projection + Mobile Result entry + `LibraryResultService.setValue` integration (including `deletedAt == nil` guard).
  - **Phase 3 — Notes Authority Convergence:** `LibraryNoteService.setNote` + `noteSet` write-back + separately authorized freeze-first lossless `sample_notes` migration.
- **Deploy Order & Rollback:** Always deploy `SpinLab-Web-Library` (additive D1 migration + new endpoints) *before* publishing `SpinLab` `WebLibraryTemplate` updates. On rollback, never drop D1 `pending_operations`, and ensure Desktop retains a compatible `/api/desktop/ops` reader (or drains `pending_operations` before downgrading) so records already in the new queue are never stranded unconsumed.

---

## 3. Minimum Acceptance Plan (For Future Implementation PRs)

All tests run against **isolated synthetic Libraries** and **test D1 / local Wrangler**, never production data:
1. **Offline & Lifecycle (C3):** Airplane mode / offline input on Growth, Result, Note → Confirm → close & reopen page while still offline (App Shell loads via Service Worker) → exact `operation_id`, `operation_hash`, and payload persist; reconnect → retry → single D1 row. Simulate `QuotaExceededError` / IndexedDB blocked → explicit error + JSON export rescue, no false success.
2. **Cloud Idempotency, Library Binding & Conflict (C4):** Lost response retry (same `operation_id`, same `operation_hash`) → single record, `duplicate: true`. Same `operation_id`, different `operation_hash` (including same `payload` with different `target` or `target_library_id`) → `409 Conflict`. Wrong `target_library_id` → refused/held on Desktop. Oversized payload → `413`, no truncation.
3. **Desktop Crash, Permanent Identity Retention & Post-Retention Replay (C5/C6):** Desktop offline while phone submits; crash after `sample.json` write before `POST /api/desktop/ops/ack`; >64 subsequent ops + Sample metadata edits + Registry sync + Trash/Restore + subsequent desktop manual edit + replay of old `operation_id` → `appliedPhoneOps` preserved, no duplicate write, no overwrite of newer value, cloud receives `applied` ACK, phone UI transitions via explicit receipt (not snapshot absence). **Post-retention replay:** after simulated payload/diagnostic compaction (retention expiry), replaying an old `operation_id` is still recognized as terminal by both D1 (`operation_id + operation_hash + terminal_status`) and Desktop Library (retained applied IDs) and never re-executes or overwrites newer values.
4. **Result Parity (C7):** Mobile and Desktop write same slot; test `0`, `null` (clear), stale `expectedCurrent`, changed `unit`/`qualifier`, trashed sample, invalid/missing `sampleUID`, and existing Workbench AHE regression.
5. **Notes Migration & Cutover (C8):** Synthetic D1 `sample_notes` with identical, blank-local, conflicting-text, orphan `sample_id`, and in-flight write cases → zero silent loss, conflicts preserved verbatim.
6. **Access & Compatibility (C10):** Phone session rejected from desktop ACK endpoint; legacy `/api/samples` clients continue working during Phase 1; iOS Safari real-device check (or explicitly documented environment limit).

---

## 4. Pending Authorization & Open Checkpoints

1. **Design Convergence & Bot Review:** Design is converged; awaiting Jack's explicit `deliver 验收通过，开始 review` authorization to mark PR #256 Ready and enter bot review.
2. **Phase 3 Notes Migration Authorization:** Separately authorize executing the freeze-first D1 `sample_notes` backup, reconciliation, and `/api/note` freeze after Phase 3 implementation acceptance.
3. **Task 11 Coordination:** If Task 11 V2 migration is significantly delayed, separately evaluate whether a minimal V1 fallback for Result/Notes is warranted.


## 5. Phase 1 实施入口（2026-12-03，#256 已合并）

本决策来自 Jack：按已合并 #256 设计合同直接开启 Phase 1 实施 Draft PR，不重新开展总体设计。以本文件 §2.1–2.4、§2.7–2.8、§3 中 Phase 1 适用验收、AGENTS.md、执行 README / SKELETON 及 Deliver 流程为约束。具体实现细节由 Worker 在合同范围内收敛；真正改变产品路线、降低验收或增加真实数据操作权限必须另行确认。

### 交付范围与顺序

1. 盘点两个仓库当前基线、V1/V2 New Sample、Growth 正式写入和既有待收路径；落实稳定 library_id、发布快照绑定、完整语义 operation_hash（JCS）、统一不可变操作与状态契约。复用现有科研领域服务，不重新实现 Growth/New Sample。
2. SpinLab-Web-Library：在独立测试 D1 / Wrangler 环境实现 additive schema、/api/ops、状态查询、Desktop pickup/ACK 和旧 API 安全过渡；并发重复提交与状态转换必须原子、同 ID 不同 hash 拒绝；永久保留紧凑终态身份、未解决请求的完整原始内容。正式 Service Auth 配置与真实部署留独立授权；测试必须证明浏览器身份不能代替 Desktop ACK。需要配套仓库改动时创建关联 Draft PR，两个 PR 作为同一 Phase 1 交付单元，互相链接、锁定验收 HEAD 与兼容/部署顺序。
3. SpinLab Desktop：在实际单写租约与目标 Library 身份下接入统一待收和回执；先正式提交再 ACK，已执行操作重放先核对持久身份、不重复写或复活已删除样品；保持 Growth order/fingerprint、held/人工确认、V1 New Sample 及原有路径。保留永久幂等记录并验证现有编辑、Trash/Restore、Registry 及后续迁移的保留要求。
4. Mobile：IndexedDB 完整原始草稿与事务性 immutable outbox、最小离线 App Shell、失败恢复/导出、明确本地保存/云端接收/正式入库/冲突状态；先本地持久成功再发送，同一请求重试保持 ID 与内容。接入 New Sample（V1/V2）及现有 V2 Add Layer/Edit Growth。不能仅凭 pending 消失或快照推断正式入库；无法本地保存必须明确告警，不承诺浏览器存储被清空或未缓存首次离线访问也可恢复。
5. 旧客户端、旧 pending 队列、缓存模板和回滚均保留明确消费/恢复路径；生产切换时先控制旧写入口再最终排空，避免漏掉最后一条旧提交。仅准备/测试部署与回退步骤，不实际切换生产。

### 验收与交付

- 隔离合成 V1/V2 Library + 测试 D1/local Wrangler + Web 浏览器与 Desktop GUI 完整端到端：断网录入、确认、关闭重开、恢复网络、电脑关闭期间云端接收、桌面提交、手机读取明确回执。对 New Sample/Add Layer/Edit Growth 逐项验证；真实 iOS Safari 若不可用必须注明未验证，不以桌面浏览器替代真机证据。
- 故障注入：本地存储失败、HTTP 回执丢失、相同/不同 hash 并发提交、错误 Library、旧基线/已删除目标、入库失败、写后 ACK 前崩溃、ACK 重试、后续人工更正、超过保留期重放；旧请求不覆盖新值、不静默丢失、不重复新建，held/拒收可恢复或明确处置。证明永久身份不因其他写入路径消失，记录测试边界。
- 权限与双版本兼容：手机不能 ACK，旧客户端和旧队列仍有安全消费路径；验证配套 PR 与主 PR 的兼容矩阵、部署及回滚清单。未经授权不操作真实 Library/D1、不改生产 Access 策略、不发布真实 Web、不执行 Task 11 迁移。
- Phase 2 Result 与 Phase 3 Notes 不在本 PR：不新增其手机表单/业务写入、不迁移 Notes、不提前冻结 /api/note；公共运输合同保留未来接入能力，不为未接入消费者建设额外平台。§3 Result/Notes 专项验收留各自阶段，不能宣称已完成。
- 按 AGENTS/Deliver 完成目标测试、全量 swift test、Web/D1 测试、相关守卫、版本 bump、构建及 required-actions；桌面 GUI 使用规定隔离环境。独立审查并报告最终精确 HEAD、配套 PR、故障验证、未验证项和收尾证据。保持 Draft 等人工验收，不自动 Ready 或合并。初始提交仅登记实施入口，不代表生产代码或验收完成。版本按最终代码与 AGENTS 规则确定（现有 v6.15.0，普通新增用户能力预计 minor v6.16.0）。
