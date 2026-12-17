# Inbox Agent Command Line

> **Status**: current (#528 phase 1: read-only preview).
> **Source**: `Sources/SpinLabApp/App/InboxAgentCommandLine.swift`, `Sources/SpinLabApp/Inbox/Agent/`.

The local Agent organizes a folder of measurements and asks SpinLab what an import would do. SpinLab
answers in JSON from the same logic the Inbox page uses, so the Agent never reimplements parsing,
matching or duplicate checks, and never writes Library files or the database itself.

## Commands

The commands run inside the app binary, with no window and no app state:

```sh
SpinLab --inbox-agent preview --input <folder> [--library <folder>] [--archive-root <folder>] \
        [--answers <answers.json>] [--out <preview.json>]
SpinLab --inbox-agent samples [--library <folder>] [--query <text>] [--out <samples.json>]
```

- Without `--library` the Library the app uses is read. The Rules Book the app uses is read, never seeded or changed.
- Output goes to stdout unless `--out` is given. `--out` may not point into the input folder, the archive or the Library.
- In an isolated launch (`ISOLATED_LAUNCH.md`) `--library` must be the isolated Library and `--out` must be inside the isolated folders.

## What a preview reuses

| Step | Shared with the Inbox page |
|---|---|
| Which files are analysis inputs | `SpinLabImportPipeline` extensions and the PPMS slim/full pairing of `InboxImportFilterService` |
| Sample, workflow, conditions | `InboxConfirmationDraftBuilder` (the page's `defaultConfirmationDraft` calls the same builder) |
| Library match and route status | `InboxRoutingState` over the active Library samples |
| Warnings | `PendingRoutePresentationBuilder` with the Registry substrate check |
| Already stored in the Library | `V2DuplicateSourceCheck` (same bytes, same Sample) |

`InboxAgentPreviewTests` checks that the preview and the page suggest the same values for the same file.

## The preview file (`spinlab.inbox-agent.preview/v1`)

- **measurements**: one per analysis input, with every file of its instrument run folder (`analysisInput`,
  `slimCopy`, `companion`). Each value carries its source: `rule` (with the rule reference), `registry`,
  `folder` (folder-name fallback), `default`, `answer` or `none`. A guess is never labelled `rule`.
- **status** per measurement: `ready`, `needsAnswer`, `alreadyInLibrary`, `duplicateInBatch` (same bytes as
  another file of this batch), `notDownloaded`, `unreadable` or `skipped`. Duplicates are judged by content, never by name.
- **personalArchive**: the destination keeps the input folder's layout under `--archive-root`. An existing file
  counts as archived only when its bytes match; a different file under the same name is a conflict, and neither file
  is touched. An input folder inside the archive is reused in place; an archive inside the input folder is refused.
- **otherFiles**: files that belong to no single measurement. They are archived with their folder, not imported.
- **questions**: each doubt once, with every measurement it affects. Its `id` (kind plus subject) stays the same
  across previews, so an answer written for one preview fits the next.
- **planDigest**: hash of the plan without its time. The same inputs give the same digest; changed input bytes change it.

Cloud placeholders (a File Provider file without its content, an iCloud `.name.icloud` stub) are listed as
`notDownloaded`. They are never read, so a preview never starts a download, and they are not treated as missing.

## Answers (`spinlab.inbox-agent.answers/v1`)

```json
{"schema": "spinlab.inbox-agent.answers/v1",
 "answers": [{"question": "sample:pn999 001", "sampleUID": "<uid from samples>"},
             {"question": "workflow:flat", "workflowID": "3w"},
             {"question": "archive-conflict:flat", "skip": true}]}
```

The Agent writes this file from the researcher's plain-language replies and runs the preview again. Answers hold
for that batch only and are never saved as rules. An answer that names no active Sample or no Rules Book workflow
keeps its question open; an answer that matches no question is listed in `unusedAnswers`.

## Limits

A preview reads the input folder, the archive root and the Library, and writes none of them. Reading the Library
database may create SQLite's transient `-wal`/`-shm` side files, as the app does. SpinLab cannot stop the Agent's own
shell from writing files directly, so until the confirmed-run entry exists only the preview is offered.
