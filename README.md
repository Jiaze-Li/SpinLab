# SpinLab

A native macOS research app for magnetic experiment ingestion, visualization, analysis, and archival. It takes in measurement files (PPMS, lock-in, AFM, RSM), confirms which sample and device each belongs to, archives them into a Library, and lets you plot, analyse and save results. An AI agent started in this repository can answer research questions about the data ([docs/SCIENCE_OPERATIONS.md](docs/SCIENCE_OPERATIONS.md)). Selected data is published to a separate web library; see [docs/ECOSYSTEM.md](docs/ECOSYSTEM.md) for the related repositories.

## Build and Run

SpinLab is a Swift package (`Package.swift`) for macOS.

```bash
./scripts/install_git_hooks.sh        # once after cloning: architecture pre-commit checks
./scripts/build_desktop_app.sh debug  # isolated test app from a branch; the owner-managed updater installs verified releases on Jack’s Mac
./scripts/run_full_tests.sh --filter <suite>  # one test suite; when to run everything: docs/architecture/TESTING_STRATEGY.md
```

## Documentation

| Document | Purpose |
|---|---|
| [docs/README.md](docs/README.md) | Overview: what SpinLab is, how data flows, what each screen is for, and where each rule lives |
| [specs/](specs/) | Product, data and UI rules |
| [docs/architecture/INDEX.md](docs/architecture/INDEX.md) | How the code is organised |
| [AGENTS.md](AGENTS.md) | Shared project instructions for AI agents. [CLAUDE.md](CLAUDE.md) imports this file for Claude Code. |
| [Roadmap issue #323](https://github.com/Jiaze-Li/SpinLab/issues/323) | Task order and progress (GitHub issues) |
