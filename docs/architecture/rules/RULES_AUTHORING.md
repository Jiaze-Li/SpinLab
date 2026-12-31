# Rules Book Authoring

The Rules Book is one folder the user chooses; its JSON files are the only source of the rules that read file names, identify samples, define workflows and fill the New Sample lists. The Rules panel edits them. The product rules for the sections are in [`specs/01_PRODUCT_RULES.md`](../../../specs/01_PRODUCT_RULES.md) (Rules Book & Measurement Conditions).

## Files

| Panel section | File | Required |
|---|---|---|
| Import Filters | `import_filters.json` | yes |
| Filename Tokenization | `filename_tokenization.json` | yes |
| Sample | `sample_identification.json` | yes |
| Workflow | `workflow.json` | yes |
| Units | none: read-only view of the app's `UnitBook` | — |
| New Sample | `library_import_rules.json` (lab options, growth material options and Growth types; any other field of its `registry` section is saved back as it was read) | no |
| none (not edited in the panel) | `measurement_mappings.json` — the Mapping Book | no |

`RulesConfigPaths` names the files. `RulesPanelSection.allCases` is the canonical order (sidebar and Save All); never iterate a `Set`.

**Mapping Book.** `measurement_mappings.json` holds the measurement mapping profiles that turn a stored V2 Source into a Dataset (`MeasurementMappingBook`, `MeasurementMappingBookLoader`). It is read at each standardization, never installed or seeded by the app, and any problem refuses the whole book. Production enables RT, AHE and 3ω (`MeasurementMappingConfiguration.production`); V1 Libraries do not use it. The reviewable default and how to install it: [`spinlab/rules/README.md`](../spinlab/rules/README.md).

## Where the book lives

- `RulesBookSettings` stores the chosen folder in Application Support `rules_book.json` (`AppInternalPaths`). No other location is resolved automatically, and nothing is written to `Sources/SpinLabApp/config/`.
- Panel state (`RulesManagementStore.rulesBookState`): `.notConfigured` shows "Select Rules Book Folder" and blocks editing; `.incompleteBook` lists missing required files and blocks editing; `.ready` shows the editor. A missing `library_import_rules.json` only marks that section "not configured".

## Startup (`RulesBookSettings.prepareAndConfigureRuleLoader`)

Runs at launch and whenever a book is chosen, before anything derives state from rules:

1. `WorkflowRegistryRetirementService.runIfNeeded` — if a legacy `workflow_registry.json` sits one level above the book, merge display names of matching workflow IDs into `workflow.json` (registry-only IDs are skipped), then delete it; an undecodable registry is moved to a backup and `workflow.json` is left unchanged.
2. `RulesBookSeeding.seedMissingRuleFilesIfNeeded` — copy any missing required file from the bundled template in `Sources/SpinLabApp/config/`; existing files are never overwritten. Bundled templates are never read as runtime rules.
3. `RulesBootstrapper.migrateRulesBookIfNeeded` — migrate schema versions up to `RulesBookMigrationVersions.targetVersions` (`sample_identification.json` 5, `workflow.json` 4), atomically, with a backup in `<book>/.backup-<timestamp>/`; migration state and failure files live in Application Support (`.migration_state.json`, `.migration_failed.json`).
4. `RulesBootstrapper.seedLibraryImportRulesIfNeeded` — a missing `library_import_rules.json` is seeded from the bundle; a version-1 file without lab or growth material options is backed up and gets the bundled lists; a file at the Growth rules version (2 or later) is never touched; a corrupt file is logged and skipped (the panel offers Repair).
5. `RuleLoader.configure` and a cache reload.

## Saving

- Each section has one save bar: **Apply** (save, keep the window), **Save** (save and close), **Discard**.
- The file hash taken when a section opened is checked before writing. A file changed outside the panel fails with `externalConflict`; the user chooses Reload External Changes or Override With My Edits. Never a silent overwrite.
- After the atomic write, in this order: `RuleLoader` cache reload, rule-set version bump, `onRulesSaved`, `onSectionSaved`, `RulesPersistenceHook.didPersist`. So the new rules are live before anyone is told, with no restart. What `onRulesSaved` refreshes across regions is in [the architecture index](../INDEX.md#rules).
- Each write of a section is recorded in the audit log (`save_rules_section`, result `saved` or `failed`; [audit log](../inbox/CONFIRM_AND_APPLY.md#audit-log)). A save refused by validation or an external change writes nothing and logs nothing.
- Closing the window with unsaved sections asks Discard Changes / Cancel / Save All; Save All saves dirty sections in `allCases` order and stops at the first failure.
- Validation at save (`SectionPersistenceStrategy`): substrate material, treatment and orientation display names must be non-empty and unique; workflow IDs non-empty, without whitespace and unique, display names non-empty, at least one match rule each; every `regex` value must compile.

## Sample section (`sample_identification.json`, schema 5)

- Batch prefixes are `sampleId.matches` entries of type `starts-with` (the only type the editor offers there).
- Substrate has three lists — Materials, Treatments, Orientations — of `{displayName, matches: [{type: equals|contains, value}]}`. Each display name also matches `equals(normalize(displayName))` implicitly. Matches are OR-ed and token-scoped; all ops are case-insensitive.
- `b` (`equals "b"`) and `baked` (`contains "bake"`) are separate treatments, not aliases.
- An origin treatment is any treatment whose normalised display name or match value is `o` (`compiledOriginTreatmentDisplayNames`).
- One token may match several lists through `contains` (for example `STO111` → material STO and orientation 111), giving two substrate tags.
- `SRO001` / `SRO110` mean an SRO film on STO(001) / STO(110): `FilenameRuleParser.substrateTokens` reads `SRO` plus three or four digits as the tokens `STO` and the digits before the substrate rules apply. This is built into the parser; the book's own entries still decide what `STO` and the digits mean.

## Consumers

- Workbench reads workflow definitions read-only through `WorkflowDefinitionStore`; workflows are edited only in the Rules panel.
- Inbox routing and Library batch prefixes reload from the shared `RuleLoader` cache after a save.

## Tests

`V515RulesBookStateTests`, `V515RulesPanelStoreTests`, `V515RulesPanelSaveValidationTests`, `V515RulesSaveImmediateEffectTests`, `V515RulesSaveSingleReloadPropagationTests`, `V515RulesEngineRegressionTests`, `V515RulesBootstrapperMigrationTests`, `V541LibraryRegistryBootstrapperTests`, `V541LibraryRegistryFallbackRemovalTests`, `V541LibraryRegistryRulesPanelTests`.

## Code Map

- `Sources/SpinLabApp/Rules/UI/RulesManagementStore.swift` — panel state, section loading, save/discard, dirty tracking, book state
- `Sources/SpinLabApp/Rules/UI/RulesPanelView.swift` — Rules window and close-with-unsaved alert
- `Sources/SpinLabApp/Rules/UI/RulesPanelSection.swift` — section enum; `allCases` canonical order
- `Sources/SpinLabApp/Rules/UI/RulesSectionShell.swift` — per-section shell, save bar, external-change alert
- `Sources/SpinLabApp/Rules/UI/SectionPersistenceStrategy.swift` — per-section load, validate and write
- `Sources/SpinLabApp/Rules/UI/Sections/WorkflowSection.swift` — Workflow section; declared inputs
- `Sources/SpinLabApp/Rules/UI/Sections/SampleIdentificationSection.swift` — Sample section; batch prefixes and substrate lists
- `Sources/SpinLabApp/Rules/UI/Sections/ImportFiltersSection.swift` — Import Filters section
- `Sources/SpinLabApp/Rules/UI/Sections/FilenameTokenizationSection.swift` — Filename Tokenization section
- `Sources/SpinLabApp/Rules/UI/Sections/UnitsSection.swift` — read-only Units view
- `Sources/SpinLabApp/Rules/UI/Sections/LibraryRegistrySection.swift` — New Sample section: lab options and growth material options
- `Sources/SpinLabApp/Rules/UI/Sections/GrowthTypesEditor.swift` — Growth Type editor inside the New Sample section
- `Sources/SpinLabApp/Rules/UI/Components/MatchRulesEditor.swift` — match rule editor
- `Sources/SpinLabApp/Rules/UI/Components/RuleExpandableRow.swift` — expandable row shared by the sections
- `Sources/SpinLabApp/Rules/UI/Components/RulesPanelErrorMatching.swift` — maps save errors to rows
- `Sources/SpinLabApp/Rules/UI/Components/SaveErrorsBadge.swift` — save error count badge
- `Sources/SpinLabApp/Rules/Storage/RulesBookSettings.swift` — chosen book folder and settings persistence
- `Sources/SpinLabApp/Rules/Logic/RulesBookSettings+Startup.swift` — startup preparation and cache reload
- `Sources/SpinLabApp/Rules/Logic/RulesFileDrafts.swift` — shared workflow and registry file models
- `Sources/SpinLabApp/Rules/Storage/RulesBookSeeding.swift` — seeds missing required files; migration target versions
- `Sources/SpinLabApp/Rules/Storage/RulesConfigPaths.swift` — file names in the book
- `Sources/SpinLabApp/Rules/Logic/RulesBootstrapper.swift` — migration and seed namespace
- `Sources/SpinLabApp/Rules/Logic/RulesBootstrapper+MigrationOrchestration.swift` — reads, migrates, verifies and atomically writes the book
- `Sources/SpinLabApp/Rules/Logic/RulesBootstrapper+SampleIdentificationMigration.swift` — `sample_identification.json` v1 → v5
- `Sources/SpinLabApp/Rules/Logic/RulesBootstrapper+WorkflowMigration.swift` — `workflow.json` v1 → v3
- `Sources/SpinLabApp/Rules/Logic/WorkflowRulesMigration.swift` — `workflow.json` v3 → v4
- `Sources/SpinLabApp/Rules/Logic/RulesBootstrapper+MigrationFiles.swift` — migration state, failure and hash files
- `Sources/SpinLabApp/Rules/Logic/RulesBootstrapper+MigrationHelpers.swift` — shared legacy match-spec expansion
- `Sources/SpinLabApp/Rules/Logic/RulesBootstrapperVerificationModels.swift` — post-migration decode check
- `Sources/SpinLabApp/Rules/Logic/RulesBootstrapper+LibraryRegistrySeed.swift` — seeds or completes `library_import_rules.json`
- `Sources/SpinLabApp/Rules/Logic/WorkflowRegistryRetirementService.swift` — one-time legacy registry retirement
- `Sources/SpinLabApp/Rules/Logic/SpinLabRuleProvider.swift` — rule loading abstraction over `RuleLoader`
- `Sources/SpinLabApp/Rules/Logic/RuleProviding.swift` — capability for cache reload and version bump, used across regions
- `Sources/SpinLabApp/Rules/Logic/RulesPersistenceHook.swift` — post-save hook
- `Sources/SpinLabApp/Library/Assets/MeasurementMappingBook.swift` — Mapping Book schema, loader and checks
- `Sources/SpinLabApp/Library/Assets/MeasurementMappingConfiguration.swift` — enabled workflows and where the book is read
- `Sources/SpinLabCore/AppInternalPaths.swift` — Application Support paths for rules state files
- `Sources/SpinLabDomain/Sidecar/RuleRef.swift` — rule reference recorded in sidecars
- `Sources/SpinLabDomain/Capabilities/AuditLogging.swift` — audit logging capability (Rules Book save events)
- `Sources/SpinLabDomain/Capabilities/AppLogging.swift` — injectable general logging capability
