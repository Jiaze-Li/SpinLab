# Handoff: SpinLab Mobile and #263 photos (2026-12-13)

Status of the work to make SpinLab Mobile the real mobile end of SpinLab and deliver #263
(photos on a Sample). Written so any tool or agent can continue from GitHub alone.

## Confirmed by Jack (do not reopen)

- Plan A: phone photos are staged in a private Cloudflare R2 bucket (Standard storage), then
  Desktop files them. No second photo authority: upload state is not an Attachment; only
  Desktop's `sample_attachments` is.
- 8 GB staging cap. It only refuses new photo uploads; Notes, Results, Growth and New Sample
  submissions are never blocked by it.
- Bytes the cloud has accepted are never dropped by time or cap. They are deleted only after
  Desktop ACKs the operation (`applied`, `rejected`, `discarded`); `held` keeps them.
- Bytes are never compressed or re-encoded (an old prototype said "compress to 2.5 MB"; that is wrong).
- Old batches get no Growth backfill. Only Growth operations that truly lack history are blocked;
  any later backfill must be one mechanism shared by Desktop and Mobile.
- v1 shows no historical photos on the web/phone.
- Mobile can only add photos (with an optional caption) to an existing Sample. Desktop does the
  formal save and all management (move, Trash, delete). Every failure is visible on both sides.
- Production deploys and real Library / real data writes need Jack's explicit yes, each time.

## Phase 1 findings (root causes)

- Phone writes were already one queue (`POST /api/ops` -> `GET /api/desktop/ops` -> ACK). The
  fragmentation was in Desktop pickup (one code path per kind, some outcomes never reported,
  unknown kinds skipped), in phone UI status/button rules (each page its own), and in legacy paths.
- Legacy `/api/samples` (old New Sample queue) is still polled by Desktop every cycle and used as a
  phone fallback. Retire Desktop pickup, phone fallback and the web endpoint together once the
  production queue is confirmed empty.
- V2 web export ignored V2 plots (V1 charts were intentionally not migrated). Fixed in #473.

## Pull requests and order

| PR | What | State |
| --- | --- | --- |
| #473 `fix/web-export-v2-plots` | Web export includes V2 plots | CI green, review READY |
| #477 `feat/263-sample-attachments` | Desktop Attachments: `sample_attachments`, add/move/Trash/delete/recovery, UI | CI green, review READY |
| #479 `feat/phone-photos` (stacked on #477) | One phone pickup table and outcome sink; `attachmentAdd` pickup; phone Photos section | CI green, review READY |
| SpinLab-Web-Library#4 `feat/263-photo-staging` | R2 staging, upload/download endpoints, migration 0005, pending-samples endpoint | 31 node tests pass, review READY; Pages preview fails until the R2 buckets exist |

Branch `test/263-mobile-batch` = #479 + main + #473, for one Mac run. Leftover branch
`debug/263-build-errors` can be deleted.

Merge order, each step only after the previous one:

1. Jack runs the Mac batch (below) and it passes.
2. Jack says yes to #477. Its first Library write upgrades the Library database from schema 5 to 6
   (adds `sample_attachments`). One way: older app builds can no longer open that Library.
3. Merge #477, then #479, then #473 (all checks green and review READY at merge time).
4. Jack enables R2 in Cloudflare (needs a card on file; usage stays in the free tier) and creates two
   private buckets: `spinlab-photos` and `spinlab-photos-preview` (Standard, public access off, no
   lifecycle rules). Bindings are already in the web repo's `wrangler.toml`.
5. Jack says yes to merging SpinLab-Web-Library#4 (merge to main = production deploy), then run
   `npx wrangler d1 migrations apply spinlab-web-library-notes --remote` (migration 0005, additive).
6. Acceptance (real write, ask Jack first): from his phone, add one photo to a test Sample; Desktop
   files it; the cloud copy is deleted after the ACK.

## Mac test batch

```
git fetch origin test/263-mobile-batch && git checkout --detach origin/test/263-mobile-batch && ./scripts/run_full_tests.sh
python3 scripts/export_static_library.py --library-root ~/Downloads/SpinLab-V2 --output-dir "$(mktemp -d)/out"
```

The export opens the Library read-only; delete its temp folder afterwards. Post the result on
#479, #477 and #473.

## Still open

- `wrangler.toml` `preview_database_id` is the production D1 id, so preview deploys use
  production data. Fix in the web repo separately.
- The phone Photos page has only been tested in Node (`scripts/tests/test_mobile_photo_cloud.py`),
  not in a real browser.
- Retire legacy `/api/samples` (see above).

## Done when

On-site use works on the phone (add photo, see its state, retry), Desktop files it with no duplicate
and no loss under network loss, Desktop offline, retry, conflict or duplicate submit; #263 merged;
legacy `/api/samples` retired. Passing tests alone is not proof.
