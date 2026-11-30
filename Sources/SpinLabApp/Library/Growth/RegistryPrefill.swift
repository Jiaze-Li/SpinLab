import Foundation

/// A Registry/Excel row turned into a *pre-fill* of the one New Sample form (C15). It never creates a Sample
/// or a Growth: the user confirms in the form and the shared commit boundary does the writing. Header → Tag
/// mapping and values go through the same Growth rules and normalizer as every other entry (historical
/// origin: ambiguous text stays as pending original text instead of being guessed).
struct RegistryPrefill: Equatable, Sendable {
    struct PossibleExisting: Equatable, Sendable, Identifiable {
        var id: String { uid }
        var uid: String
        var displayName: String
    }

    var batchId: String
    var substrates: [NewSampleFields.Substrate]
    var growthTypeID: String
    /// Tag ID → text for the form (normalized canonical values).
    var inputs: [String: String]
    /// Registry text that could not be mapped or understood; shown for the user to decide, never dropped.
    var pending: [GrowthPendingItem]
    /// Samples of the same Batch with the same substrate: a *hint* ("may already exist: Edit / Add Layer").
    /// Never merged and never a reason to skip the user's explicit New/Edit choice.
    var possibleExisting: [PossibleExisting]

    static func make(
        registrySamples: [LibrarySample],
        registryBatch: LibraryBatch,
        existing: LibraryIndex?,
        growthTypeID: String = GrowthTypeID.pld,
        rules: GrowthRules,
        classifier: SubstrateSemanticClassifier
    ) -> RegistryPrefill {
        let rawFields: [GrowthRawField] = registryBatch.metadata
            .filter { LibraryBatch.isGrowthMetadataKey($0.key) || rules.resolve(header: $0.key, growthTypeID: growthTypeID) != nil }
            .sorted { $0.key < $1.key }
            .map { GrowthRawField($0.key, $0.value) }
        let normalized = GrowthNormalizer.normalize(
            fields: rawFields, growthTypeID: growthTypeID, origin: .historical(pldConventions: growthTypeID == GrowthTypeID.pld),
            rules: rules, enforceRequired: false)
        var inputs: [String: String] = [:]
        for (tag, value) in normalized.parameters where value != .unknown { inputs[tag] = GrowthLayerPresenter.valueText(value, tag: nil) }
        if let date = normalized.occurredOn { inputs[GrowthTagDictionary.growthDateTagID] = date }

        var substrates: [NewSampleFields.Substrate] = []
        for sample in registrySamples {
            let raw = sample.substrateRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            let material = classifier.material(inSegment: raw)
            let substrate = NewSampleFields.Substrate(
                treatment: classifier.treatments(inSegment: raw).sorted().joined(separator: " "),
                material: material ?? raw, orientation: classifier.orientation(inSegment: raw) ?? "")
            if !substrates.contains(substrate) { substrates.append(substrate) }
        }

        let wanted = Set(registrySamples.map { $0.substrateDisplay.lowercased() })
        let hints: [PossibleExisting] = (existing?.samples ?? [])
            .filter { $0.batchId.caseInsensitiveCompare(registryBatch.id) == .orderedSame && $0.deletedAt == nil && wanted.contains($0.substrateDisplay.lowercased()) }
            .map { PossibleExisting(uid: $0.sampleUID ?? $0.id, displayName: $0.displayName) }
        return RegistryPrefill(batchId: registryBatch.id, substrates: substrates, growthTypeID: growthTypeID, inputs: inputs,
                               pending: normalized.pending, possibleExisting: hints)
    }
}
