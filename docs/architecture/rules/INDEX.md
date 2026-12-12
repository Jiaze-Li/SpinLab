# Rules Architecture — Dispatch Entry

> **Source**: `docs/architecture/INDEX.md` 负责 region 级派发；本文件记录 Rules 区规矩（具体边界风险与测试见 [`../INDEX.md`](../INDEX.md#rules)）。

## Area Rules

Area rules add to the seven architecture rules in [`../INDEX.md`](../INDEX.md); statuses are verified the same way.

- **R1. Rules read failures are reported.** A failed read or decode of Rules data (Rules Book settings, import rules, rule-set state, workflow definitions) is thrown, logged through `AppLogger`, or handed on so the UI can show it; it is never turned into `nil`, `false`, an empty value or a silent default ("not configured", skipped rules, version reset to 1), or only printed to stderr. (Rule 5 in Rules; checkups #366 (#369) and #417 (#423) found the same problem twice.)

| ID | Status | How it is kept |
|---|---|---|
| R1 | Enforced | `scripts/check_library_failures_reported.py` (--area rules; silent catch blocks and try? on file or JSON operations in the Rules area; the baseline is empty since #423, so any new finding fails) |
