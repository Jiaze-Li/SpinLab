# Inbox Routing Pipeline

A dropped file becomes a pending item with a parsed reading, a route plan and a queue verdict. Nothing is archived at this point: parsed values are suggestions until the user confirms ([`specs/01_PRODUCT_RULES.md`](../../../specs/01_PRODUCT_RULES.md)).

## Intake

1. `InboxImportFilterService` expands the dropped files and folders (hidden files skipped) and keeps files whose extension is in `import_filters.json` `supportedFileExtensions` and not in `ignoredFileExtensions`; both lists are read live from the active Rules Book.
2. Duplicates are dropped before a pending item exists. The rule is in [`specs/01_PRODUCT_RULES.md`](../../../specs/01_PRODUCT_RULES.md) (Safety contract). Implementation: `DuplicateGuard` refuses a file whose normalised original path or case-insensitive file name, and then `InboxFeatureStore.startImportFiles` one whose SHA-256 content fingerprint (`ContentFingerprintService`), is already in the pending queue, in the Workbench's archived records, in a V1 Library's `batches/**/measurements/` files or sidecars (`SpinLabAppState+ImportDeduplication.swift`), or earlier in the same drop. In a V2 Library the per-Sample check is `V2DuplicateSourceCheck`, shown when targets are confirmed.
3. `SpinLabImportPipeline` (`ImportPipeline.swift`) turns each accepted file into a `PendingImport` carrying the filename reading.

## Layers

`Sources/SpinLabApp/Inbox/Logic` is split by stage. The filename grammar itself (tokenization, sample IDs, substrate, workflow and tag rules) lives in `Rules/Logic` because the Rules Book owns it.

| Stage | Where | Does only |
|---|---|---|
| Parse | `FilenameRuleParser` (Rules); `Parse/SampleKeyNormalizer.swift` (Inbox) | Read sample, substrate, workflow, tags, channels and conditions from the name and folders; normalise a sample key for matching. No routing decision. |
| Route | `Route/RoutePlanner.swift`, `Route/FileRoutingRuleBook.swift` | Build the candidate `RoutePlan` and per-channel resolutions. No verdict. |
| Match | `Match/DrawerMatchEngine.swift` | Resolve a sample key to one Library sample. |
| Evaluate | `Evaluate/PendingRoutingSnapshotEvaluator.swift`, `PendingRoutingRuleBook.swift`, `RoutingExplanationBook.swift` | Build the `PendingRoutingSnapshot` (scopes, warnings, verdict). |
| Presentation | `Presentation/PendingRoutePresentation.swift` | Turn the snapshot into labels, badges and warnings. |

Dependency limits: Route may use Parse and Rules, never Presentation; Evaluate uses Route and Match outputs, never parser internals; Presentation reads Evaluate outputs only and never loads rules or matches. The App layer reaches routing only through `InboxRoutingState` and the capabilities in `Route/RoutingCapabilities.swift` (`RoutePlanningCapability`, `RouteSnapshotEvaluationCapability`, `DrawerMatchingCapability`, `RuleRuntimeCapability`).

## Parse

- Sources: the file name and up to four enclosing folders. A sample is decided by the nearest level that names one; farther levels never override or merge, and a farther level naming a different sample adds a warning. Folder tags and measurement names come only from the levels `filename_tokenization.json` `sources` enables (`parent` = nearest folder, `grandparent` = the next three). The product rule is "Value priority for file attribution" in [`specs/01_PRODUCT_RULES.md`](../../../specs/01_PRODUCT_RULES.md).
- Sample IDs come from `sample_identification.json` `sampleId.matches` (`starts-with` prefixes); substrate and workflow vocabulary are Rules Book entries ([Rules Book authoring](../rules/RULES_AUTHORING.md)). Patterns are not hard-coded in Swift; the one built-in reading is `SRO<face>`.
- Channel aliases come from `filename_tokenization.json` `channel.aliases`.
- Conditions come from workflow-declared inputs and `UnitBook` (`WorkflowInputRecognizer`).

## Route

Per channel, the sample key is `channelSampleKey ?? fileSampleKey ?? folderSampleKey` (a folder key only when exactly one folder sample was found). Channels are grouped by sample key into route targets, so one rule covers both one file → one sample and one file → several samples.

- File-level information may fill a missing channel sample key; one channel never fills another.
- Unresolved or conflicting sample information is never routed silently: it ends as review-required.

## Match

`DrawerMatchEngine.candidates` first takes a unique exact canonical-key match. Otherwise the input's matching tokens (`SampleTokenization`) must be a subset of the candidate's tokens, and any batch, orientation or material that both sides resolve must agree. Exactly one candidate matches; zero or several leave the scope unmatched (`?`).

## Evaluate

| Condition | Result |
|---|---|
| A channel resolution has a non-empty sample key | It becomes a scope |
| The scope carries a resolution warning | `warningReason = upstreamResolutionWarning` |
| No resolution warning and no matched sample | `warningReason = noMatchingLibraryDrawer` |
| Any scope channel is not `file` | `mode = channelLevel` |
| Scopes non-empty and all matched | `verdict = libraryMatched` |
| Otherwise, including no scopes | `verdict = reviewRequired` |
| Unresolved channels plus unmatched scopes | `unresolvedScopes` (de-duplicated, order kept) |

No scopes means no reliable sample signal, so the item is review-required. Unresolved route metadata alone does not force review when every scope still matches exactly one sample.

### Substrate check

`InboxRoutingState` compares the substrate the file name states with the substrates of the active Library samples of the batch it names (`SubstrateMatchRuleBook`) and keeps the result in the snapshot's `substrateWarning`. It warns when none or several of them fit; substrate words that the rules do not know fit every sample. A sample without a stored substrate is left out. A file name without substrate words, or a batch the Library does not hold, gives no substrate warning. The warning informs the user; it never changes the verdict.

In a V2 Library, Apply eligibility does not use this verdict: it needs the user's explicit V2 targets ([Confirm and apply](CONFIRM_AND_APPLY.md)).

## Tests

`V211RoutePlannerTests.swift`, `V221DrawerMatchEngineTests.swift`, `V221RoutePresentationTests.swift`, `V221RoutingExplanationTests.swift`.

## Code Map

- `Sources/SpinLabApp/Inbox/Logic/InboxImportFilterService.swift` — expands drops, filters by extension, runs the duplicate guard
- `Sources/SpinLabApp/Inbox/Logic/DuplicateGuard.swift` — refuses a file already known by path or file name
- `Sources/SpinLabApp/Inbox/Logic/V2DuplicateSourceCheck.swift` — per-Sample duplicate Source check in a V2 Library
- `Sources/SpinLabApp/Inbox/Logic/ImportPipeline.swift` — extension filter from the Rules Book and `PendingImport` construction
- `Sources/SpinLabApp/Rules/Logic/FilenameRuleParser.swift` — tokenization and layered semantic extraction
- `Sources/SpinLabApp/Inbox/Logic/SampleIDParser.swift` — sample ID of a file name, for files whose hints carry none
- `Sources/SpinLabApp/Rules/Logic/SampleSemanticDescriptor.swift` — semantic descriptor of a sample key
- `Sources/SpinLabApp/Rules/Logic/SampleTokenization.swift` — token sets for coverage matching
- `Sources/SpinLabApp/Inbox/Logic/Parse/SampleKeyNormalizer.swift` — sample-key normalisation for matching
- `Sources/SpinLabApp/Inbox/Logic/Route/RoutePlanner.swift` — candidate route plan and channel resolutions
- `Sources/SpinLabApp/Inbox/Logic/Route/FileRoutingRuleBook.swift` — routing rule evaluation
- `Sources/SpinLabApp/Inbox/Logic/Route/RoutingCapabilities.swift` — capability contracts used by the App layer
- `Sources/SpinLabApp/Inbox/Logic/Match/DrawerMatchEngine.swift` — sample matching against the Library index
- `Sources/SpinLabApp/Inbox/Logic/Evaluate/PendingRoutingSnapshotEvaluator.swift` — snapshot from route and match signals
- `Sources/SpinLabApp/Inbox/Logic/Evaluate/PendingRoutingRuleBook.swift` — verdict rule
- `Sources/SpinLabApp/Inbox/Logic/Evaluate/RoutingExplanationBook.swift` — warning reasons
- `Sources/SpinLabApp/Inbox/Logic/SubstrateMatchRuleBook.swift` — fits a file name's substrate to the Library samples of its batch
- `Sources/SpinLabApp/Inbox/Logic/LibraryBatchNames.swift` — the batch names one Library batch ID gives
- `Sources/SpinLabApp/Inbox/Logic/Presentation/PendingRoutePresentation.swift` — UI-facing route and warning projection
- `Sources/SpinLabApp/Inbox/State/InboxRoutingState.swift` — the App layer's only routing surface
- `Sources/SpinLabApp/Rules/Logic/RuleLoader.swift` — runtime rule loading and cache
- `Sources/SpinLabDomain/Routing/FilenameRuleSetSchema.swift` — Codable schema of the filename rule set, shared by Inbox routing and Rules authoring
- `Sources/SpinLabApp/Rules/Logic/FilenameRuleSet.swift` — compiled rule set and evaluator
- `Sources/SpinLabApp/Rules/Logic/ConditionFieldCatalog.swift` — condition field labels
- `Sources/SpinLabApp/Rules/Logic/WorkflowInputRecognizer.swift` — workflow-declared inputs and `UnitBook` recognition
