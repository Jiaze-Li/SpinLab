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


## 6. Phase 2 实施入口（2026-12-03，Phase 1 已合并）

本决策来自 Jack：Phase 1 主仓库 #258（merge `1244ac43`）与配套 Web-Library #2（merge `f7550bae`）均已合并，直接开启 Phase 2 Mobile Result 实施 Draft；不重新开展总体设计。以本文件 C1–C7、C9–C10、§2.5、§3 的适用验收及 Task 4/12、SKELETON、AGENTS、Deliver 为合同。Phase 1 生产部署和真机验收可以并行进行，但 Phase 2 的生产发布必须等待其通过；代码合并不代表生产部署成功。

### 交付范围

1. 核对 Phase 1 已合并的操作 envelope、IndexedDB draft/outbox、服务端状态与永久身份保留、Desktop pickup/held UI，以及 LibraryResultService 实际写入和 V2 路由。复用现有公共机制，不建立第二套 Result Catalog、队列、同步系统或科研写权威。
2. 由 Desktop 正式 Catalog 和 Sample 磁盘权威生成一致的 Web Result 投影；发布全部有效 Definition（ID、名称、单位、限定条件）及各活跃 Sample 的当前值，保留数值精度、0 与未填写的区别、Library ID、稳定 Sample UID 与真实基线。不得依赖可能过期的 index 推断 Result，不能把损坏/不可读的 Catalog 当空表发布。保持 Growth、Search/Compare 和既有 Web 行为，不引入未经要求的 Result 搜索/统计功能。
3. 在现有 Mobile Sample 详情加入 Results：读取同一 Catalog、查看已有值、直接填写有限数值、明确 Confirm/Replace/Clear；手机确认即人工确认，无冲突时 Desktop 自动正式入库。使用同一 draft/outbox、状态/回执与导出救援，草稿绑定 Library + Sample UID + Definition ID 及原始基线，目标切换不覆盖其他草稿，确认后锁定内容，重试保持原 ID/hash。对同槽多个在途编辑给出明确提示或按已批准合同处理，不能默默覆盖、重复执行或丢原始输入。
4. Desktop 接入 resultSet：只接受目标 Library/V2 Sample UID/Definition ID 的一致绑定，核对当前数值与 Definition 的科研语义（名称/单位/限定等相关变化不得静默接受），在已有 LibraryResultService 正式写入边界下完成磁盘重读、单写租约、基线校验、有限值校验及 Trash 拦截（包括无 writeGuard 的直接调用）。正常提交无需桌面二次确认；旧基线、Definition 变化、目标无效等保留明确 held/拒绝原因，用户可查看原值和请求值，按现有约束确认或放弃。不得按时间戳猜测胜负。正式 Result 值及永久 appliedPhoneOps 身份须在同一次 sample.json 原子提交中保存；重放先核对已执行身份，写后 ACK 前崩溃、后续人工改值或永久删除/迁移不得导致重复写入、错误 ACK 或复活对象。所有相关 Sample 编辑、Registry、Trash/Restore、迁移/备份路径必须保留永久身份或等效恢复保护。现有 AHE/Workbench 显式赋值继续复用唯一权威，不改科研算法。
5. V2/稳定 Sample UID 路径优先；不建设长期 V1 fallback，不执行 Task 11 正式迁移。V1 现有桌面 Result、Mobile New Sample 及 Phase 1 行为保持，若生产库仍为 V1，明确展示 Mobile Result 尚不可用/需迁移，不创建虚假的 UID 或跨库映射。Phase 3 Notes、历史 D1 notes 迁移及旧 note API 下线不在范围。若确需 Web-Library 配套改动，建立关联 Draft 并作为同一 Phase 2 交付单元；先核对已有 /api/ops 对 resultSet 的支持，不为形式创建额外 PR。

### 验收与交付

- 在隔离合成 V2 Library + 测试 D1/服务环境进行真实 Mobile 浏览器 → HTTP → Swift Desktop 正式写入 → 磁盘重读 → 手机明确回执闭环，不以直接伪造 ACK 代替正式入库；验证用户新建 Definition 后发布出现对应手机槽位、样品 A/B 隔离、0/空/有限数值、修改与清空、同值重试、重启读回、离线关闭重开及草稿恢复。
- 故障测试：同一请求丢响应/重复点击/重放、同 ID 异 hash、错误 Library/Sample/Definition、过期数值和定义、跨槽/跨库草稿、切库竞态、Trash/删除、写后 ACK 前崩溃、后续人工改值后的旧操作重放、永久回执保留与迁移路径；失败不覆盖、不丢记录、不假报已保存。真实 GUI 使用规定隔离环境，若工具或真机不可用据实记录，不将替代测试宣称为真机/生产验证。
- 全量 Swift、Web/Python 与相关云端测试，Phase 1 New Sample/Growth 及现有 Desktop Result/AHE 回归，AGENTS 规定守卫、构建、required-actions 与 Deliver 独立审查；报告两个仓库（如有配套）的精确 HEAD、实际测试及未验证项。按实际改动和版本规则在交付时 bump（当前 v6.16.0，预计 minor v6.17.0）。
- 仅实施与隔离验证；不修改真实 Library/D1、不生产发布、不改生产 Access、不执行 Notes/Task 11 真实迁移；生产部署与真机验收作为独立工作，保持本 PR Draft 待人工验收，不自动 Ready 或合并。初始提交仅登记实施入口，不代表生产代码已完成。


## 7. Phase 3 实施入口（2026-12-04，Phase 2 已合并）

用户确认的产品决定（本决策来自 Jack）：New Sample 的 Note 与 Sample 详情页的 Notes 是同一个科研字段。创建时可写，创建后手机及桌面均可随时查看、补充和修改同一 Note。Purpose 是独立字段，不属于 Note。Phase 2 #261 已合并（merge `9c616c5`）；直接实施 Phase 3，不另行总体设计。

### 7.1 语义收敛（覆盖 C8 中旧 Purpose + Note 展示回退约定）

- 唯一正式 Note 权威为 `sample.json.notes`；New Sample 的桌面、手机入口均在创建时写该字段，详情页沿用同一字段。每个 Sample 一份 Note；不新增独立的“创建 Note”“后续 Notes”、历史版本产品功能或第二套科研权威。
- Purpose 保留独立科研含义与现有编辑入口，不再自动拼入 Notes。对于历史样品，正式 `notes` 存在时优先使用（显式空字符串表示已清空，不回退）；仅缺少正式 Note 时读取旧 `metadata["note"]`。旧 `metadata["purpose"]` 仍独立保留。不得用自动字符串拆分清理已正式保存的 Purpose + Note 组合文本，也不得删除历史 metadata；历史正式 Note 与旧 Note 不一致时保留来源原文，迁移报告标明差异，不能自动覆盖现有正式 Note。新建样品不再双写旧 metadata Note；现有消费者需核查兼容性。空值、缺失、清空和换行规范须统一，不能清空后复活旧文本。
- 对已进入 Phase 1 Outbox 或旧 /api/samples 的 New Sample，原有 note 字段仍须正确映射至正式 notes；不损害尚未完成传输的历史生长记录。V1/V2 New Sample 与既有桌面 Note 功能保持；Mobile 详情 Note 写回按已确认的 V2 稳定 Sample UID 路线，不新增长期 V1 fallback。

### 7.2 实施范围

1. 复用 C1–C10、Phase 1 可靠写回基础及 Phase 2 已验证的冲突模式。新增或收敛专门 `LibraryNoteService.setNote` 作为正式 Note 更新边界，桌面详情编辑和 Mobile `noteSet` 共同调用。New Sample 创建路径直接初始化同一正式字段。核对所有现有 Note 消费者（导出、Registry、Sample 编辑、Trash/Restore、迁移）与旧数据兼容；普通更新不能覆盖或清除正式 Note 与永久操作身份。
2. 从真实磁盘生成 Note 投影和原始文本哈希（统一 UTF-8、CRLF→LF、保留其余字符及 Unicode；缺失与显式清空的规则明确）。手机在现有 Sample 详情编辑同一 Note，不建立新的页面体系。复用草稿、Outbox、重试、导出救援及回执；原始文本/基线和 Library+Sample UID 绑定，断网关闭重开可恢复；同目标多条未完成请求独立保留、明确提示，不先删旧请求再建新请求。不静默将原始草稿重新基线化；删除/缺失目标的草稿仍可导出。
3. Desktop `noteSet` 必须校验 Library、V2 UID、目标、原始 Note hash、合法文本与租约，在同一正式写入边界原子保存 Note 及 `appliedPhoneOps`；正常请求自动应用，无冲突不再要求人工二次确认。过期基线进入 held；展示手机原始/请求与桌面当前文本，支持明确选择或人工合并，确认必须绑定用户看到的当前文本快照，再变化则重新提示；任何一方原文不得因冲突、失败、重试而无声丢失。复用 Phase 2 的原子回执保护，不重复应用、不复活删除样品、不写错库；同 ID 异 hash 拒绝。不得以时间戳自动判定文本胜负。
4. 历史 D1 `sample_notes` 的迁移严格执行 C8 freeze-first：先冻结旧写入并排空在途请求，再做最终不可变备份、逐行核对，保留匹配冲突、歧义、孤儿、旧 metadata note 与已正式保存文本的原始证据。匹配以可验证的唯一 Library/Sample 身份为准，不按相似名称猜测；对于无法确认来源 Library 的行，保留待人工核对，不自动导入。比较对象以本节新 Note 解析语义为准，不再以 Purpose 拼接后的显示文本当成 Note 权威。仅经验证的无冲突且未填写正式 Note 可进入自动导入计划，明确区分显式清空与未填写；有冲突交用户裁决。保留历史 D1 及备份，不 DROP TABLE，不以迁移覆盖历史文本。
5. 若需改 Web-Library 的旧 `/api/note` 写入冻结与迁移读取接口，创建关联 Draft PR，采用默认不启用生产冻结的明确开关与有权限的操作路径，配套部署、回滚说明及隔离测试。切换新 Mobile Note 入口前须完成生产迁移验收；旧客户端必须看到明确只读/维护提示，不能误报保存成功。回滚保留新旧数据、待收操作和回执，不能恢复双写或使已确认记录不可达。

### 7.3 验收及授权边界

- 真实浏览器 → HTTP → Swift 正式入库 → 磁盘重读 → 手机回执；覆盖手机和桌面 New Sample Note 创建、之后两端编辑同一字段、Purpose 独立、历史 Note 回退及显式清空后不复活、中文/多行/Unicode、断网重开、跨样品/跨库草稿、同槽多条请求、丢响应/重复/重放、过期确认、切库租约、Trash/删除、写后 ACK 前崩溃、人工修改后重放、永久回执及现有 Result/Growth 回归。
- 合成 D1 和隔离 Library 验证冻结、在途写入排空、备份完整性、幂等 dry-run/导入、匹配/冲突/孤儿/歧义/显式清空、人工核对报告、无损回滚与数量/哈希核验。实施验收只允许合成数据，不能把模拟结果称为生产迁移成功。
- 全量 Swift、Web/Python、相关云端测试与 AGENTS/Deliver 守卫、隔离 GUI（工具受限据实报告）、构建和 required-actions；报告精确 HEAD、已运行测试、未验证项与配套 PR（如有）。并行测试如有竞争不得宣称已通过。当前 v6.17.0，预计 minor v6.18.0（最终按 AGENTS 与实际改动确定）。
- 本 PR 仅授权代码实施和隔离验收，保持 Draft 待人工验收。**不授权生产 D1 备份/冻结/迁移、真实 Library 批量迁移、生产 Access/部署、发布 HTML 或 Task 11 迁移。** Phase 1/2 生产验收及 Phase 3 迁移执行须独立授权和验证。初始提交仅登记实施合同。
