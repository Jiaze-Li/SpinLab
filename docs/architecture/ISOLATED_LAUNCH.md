# Isolated launch mode (GUI test isolation)

Status: active. Owner: `IsolatedLaunch` (`Sources/SpinLabCore/IsolatedLaunch.swift`).

Changing `HOME`, the bundle identifier or copying the `.app` does **not** isolate SpinLab:
Application Support resolves through the user record. Use this explicit contract instead.

## Launching

```
SpinLabApp --spinlab-isolated-config <dir> --spinlab-isolated-library <dir> [--spinlab-isolated-selftest]
```

or `SPINLAB_ISOLATED_CONFIG_DIR` / `SPINLAB_ISOLATED_LIBRARY_ROOT` (an argument and an
environment value that disagree are refused). Giving any of these flags makes the launch an
isolated test launch, and then **both** paths are mandatory.

`--spinlab-isolated-selftest` runs the real startup path headlessly (no window), prints a JSON
report and exits 0.

`LaunchArgumentGate` then reads every remaining word before any live service or tool runs. A tool without a window
(`--inbox-agent`, `--background-intake`, the migration modes) starts only when its flag is the first word, and reads its own
words strictly. `--version` prints the version and exits 0. Only the options above and the single-dash arguments macOS and
Xcode add (`-psn_…`, `-NS…`, `-_NS…`, `-Apple…`, `-com.apple.…`, with their values) start the app. Any other word, an unknown
option or a loose one, prints an error and exits 2.

## Contract (fail-closed, checked before any live service is built)

- Both directories must be absolute, normalized, existing, not symbolic links, and contain the
  marker file `.spinlab-isolated-test-root` whose body is `spinlab-isolated-test-root-v1`.
  The harness creates the marker deliberately; a real Library never has it.
- No symbolic link inside either root may point outside it; roots with more than 50 000 entries
  are refused as "not a synthetic fixture".
- Neither root may equal, contain or sit inside `~/Library/Application Support/SpinLab` or
  `.../com.spinlab.app` (user-record and `FileManager` homes); config and Library must not overlap.
- Stored `library_settings.json` / `rules_book.json` in the config directory must not point outside
  the isolated roots (the Library Root is forced to the isolated one; bookmarks are dropped).
- Before accepting any path, the launch does a read-only look at the real saved settings
  (Application Support `SpinLab` and `com.spinlab.app`). Every location they name (Library Root,
  bookmark target, backup) is protected: an isolated root equal to, inside, or
  containing one is refused. If a settings file exists but is unreadable, corrupt, has a relative
  path, an unresolvable bookmark, or is a dangling link, the real Library location cannot be
  established and the launch is refused. Nothing is written and no security scope is started.
- A refusal prints the reason and exits with status 78 without touching production data.

Settings, interaction snapshot, logs, pending imports, projects, archive scan and research topic save requests (`research-save-requests/`) live in the config directory; the Library lives in the isolated Library Root. An isolated command and an ordinary app therefore never see each other's topic-save requests. The research publish authorization and the publisher's private clone (`research-publish/`) live in the config directory too. In an isolated launch `topics publish-scope set` and `topics publish` accept only a remote that is a repository inside the isolated folders, a Web Repository inside them and a local test site (loopback), so no real remote or site can be named. Changing the Library Root, backup path or Rules Book at runtime is limited to the isolated folders.

## Production phone intake and web publish boundaries

- **Production phone intake is disabled by construction:** Whenever `IsolatedLaunch.active != nil`,
  background polling, manual refresh, and held-submission confirmations/discards must not read
  production Keychain credentials (`KeychainPhoneAccessTokenStore`) or construct/invoke live
  queue transports (`URLSessionPendingSampleTransport`, `URLSessionPhoneOperationTransport`).
  Background triggers are silent no-ops; manual refresh reports that production phone intake is
  disabled in isolated test mode.
- **Publishing Rules Book:** an isolated launch hands the publish script the Rules Book of its own configuration. Without one the export stops with a reason; it never falls back to the user's Rules Book.
- **Web publishing path confinement:** `webLibraryRepoPath` is stripped on load and rejected on
  update unless it points inside the isolated roots.

Ordinary launches (no flags) are unchanged.

## Synthetic measurement mappings (test only)

Production maps RT, AHE and 3ω (`3w`) from the active Rules Book. An isolated launch may replace that from its own
configuration directory: `synthetic_mappings/enabled_workflows.json` (a JSON list of workflow IDs)
next to `synthetic_mappings/measurement_mappings.json`. Ordinary launches never read these files
(`MeasurementMappingConfiguration.resolve`).

## Seeded Inbox drop (test only)

An isolated launch plans a folder at start-up through the Inbox's folder-drop entry when the config directory holds
`seed_inbox_drop.txt` (one folder path per line, relative to the config directory and inside it). The open panel and
drag-and-drop are system interactions that background GUI acceptance cannot drive, so this is the Inbox page's
non-GUI entry (`InboxSeededDrop`). Ordinary launches never read the file.

## Verifying a run

Hash the production files and the isolated fixtures before and after. For belt-and-braces on a
developer machine, run the process under `sandbox-exec` with a profile that kills it on any
read/write of the production folders.
