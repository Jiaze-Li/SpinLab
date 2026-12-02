import Foundation

/// Desktop entry points to the shared Growth commit boundary (New Sample first Growth, Add Layer, Edit).
/// All three go through `LibraryStore` growth commits; the UI never writes Growth data itself.
extension SpinLabAppState {
    /// Effective Growth rules, or the reason the Rules Book is invalid (Growth entry is then blocked, not guessed).
    func growthRulesResult() -> Result<GrowthRules, Error> { GrowthRulesSource.current() }

    func growthFormDefinition(typeID: String, rules: GrowthRules) -> GrowthFormDefinition? {
        GrowthFormDefinition.make(rules: rules, growthTypeID: typeID,
                                  labOptions: NewSampleFields.labOptions(), materialOptions: NewSampleFields.growthMaterialOptions())
    }

    private var growthRootURL: URL? {
        guard let path = libraryFeatureStore.librarySettings.rootPath, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    func loadGrowthRecord(batchID: String) -> GrowthBatchRecord? {
        guard let root = growthRootURL else { return nil }
        return try? libraryFeatureStore.libraryStore.loadGrowthRecord(batchID: batchID, rootURL: root)
    }

    func growthParticipantStates(_ growth: LibraryGrowth, batchID: String) -> [String: GrowthParticipantState] {
        guard let root = growthRootURL else { return [:] }
        return libraryFeatureStore.libraryStore.growthParticipantStates(of: growth, batchID: batchID, rootURL: root)
    }

    @discardableResult
    func createNativeSamplesWithGrowth(drafts: [CreateNativeSampleDraft], growth: FirstGrowthRequest, rules: GrowthRules) -> CreateSamplesWithGrowthOutcome {
        libraryFeatureStore.libraryDrawerError = nil
        libraryFeatureStore.libraryDrawerMessage = nil
        let outcome = NativeSampleCreationService().createSamplesWithFirstGrowth(
            drafts: drafts, growth: growth, rootURL: growthRootURL, libraryStore: libraryFeatureStore.libraryStore,
            settings: libraryFeatureStore.librarySettings, rules: rules)
        switch outcome {
        case let .success(result):
            libraryFeatureStore.growthRevision += 1
            applyExistingIndex(result.index)
            if let first = result.samples.first {
                navigate(to: .libraryDrawer(prefix: LibrarySort.batchSortKey(result.batch.id).prefix, batchId: result.batch.id, sampleId: first.id))
            }
            libraryFeatureStore.libraryDrawerMessage = "Created \(result.samples.count) sample\(result.samples.count == 1 ? "" : "s") with their growth."
        case let .failure(error):
            libraryFeatureStore.libraryDrawerError = error.localizedDescription
        }
        return outcome
    }

    func appendGrowth(_ submission: GrowthAppendSubmission, rules: GrowthRules) -> Result<GrowthCommitReceipt, GrowthCommitError> {
        guard let root = growthRootURL else { return .failure(.requiresV2Library) }
        do {
            let receipt = try libraryFeatureStore.libraryStore.commitGrowthAppend(submission, rootURL: root, rules: rules)
            libraryFeatureStore.growthRevision += 1
            loadExistingDrawers()
            libraryFeatureStore.libraryDrawerMessage = "Added growth layer."
            return .success(receipt)
        } catch let error as GrowthCommitError {
            libraryFeatureStore.libraryDrawerError = error.localizedDescription
            return .failure(error)
        } catch {
            return .failure(.batchUnreadable(submission.batchID))
        }
    }

    func editGrowth(_ submission: GrowthEditSubmission, rules: GrowthRules) -> Result<GrowthCommitReceipt, GrowthCommitError> {
        guard let root = growthRootURL else { return .failure(.requiresV2Library) }
        do {
            let receipt = try libraryFeatureStore.libraryStore.commitGrowthEdit(submission, rootURL: root, rules: rules)
            libraryFeatureStore.growthRevision += 1
            loadExistingDrawers()
            libraryFeatureStore.libraryDrawerMessage = "Saved growth changes."
            return .success(receipt)
        } catch let error as GrowthCommitError {
            libraryFeatureStore.libraryDrawerError = error.localizedDescription
            return .failure(error)
        } catch {
            return .failure(.batchUnreadable(submission.batchID))
        }
    }

    /// Pre-fill of the New Sample form from the Registry preview of one batch. Read-only: it writes nothing.
    func registryPrefill(forBatch batchID: String) -> RegistryPrefill? {
        guard let preview = libraryFeatureStore.libraryPreview?.index,
              let batch = preview.batches.first(where: { $0.id == batchID }),
              case let .success(rules) = growthRulesResult() else { return nil }
        let samples = preview.samples.filter { $0.batchId == batchID }
        let existing = growthRootURL.flatMap { try? libraryFeatureStore.libraryStore.readOnlyCompleteIndex(rootURL: $0) }
        return RegistryPrefill.make(registrySamples: samples, registryBatch: batch, existing: existing, rules: rules,
                                    classifier: SubstrateSemanticClassifier(compiled: SpinLabRuleProvider.shared.ruleSet().compiled))
    }
}
