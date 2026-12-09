import Foundation
import SpinLabDomain

// MARK: - Task 11 P2a — source-independent semantic column lookup (design-11-p2 §4.2)
//
// Analysis asks for a meaning, never for a file suffix or a raw column name. Zero or several matches
// are refusals; unmapped auxiliary columns are invisible here.

struct SemanticColumnQuery: Equatable, Sendable {
    var quantity: PhysicalQuantityID
    var role: SignalRole? = nil
    var harmonic: HarmonicSpec? = nil
    var component: SignalComponent? = nil
    /// `nil` = any origin. A file may carry both the setpoint and the reading of one quantity.
    var valueOrigin: SignalValueOrigin? = nil
    /// `nil` = every channel confirmed for the owning Sample; name it when there are several.
    var channelID: String? = nil
}

enum SemanticColumnLookupError: Error, Equatable {
    case unmappedDataset(datasetID: String)
    case missingColumn(SemanticColumnQuery)
    case ambiguousColumn(SemanticColumnQuery, matchCount: Int)
    case channelNotConfirmed(channelID: String)
    case missingAmplitudeBasis(PhysicalQuantityID)
    case unconfirmedHarmonic(PhysicalQuantityID)
}

struct ResolvedSemanticColumn: Sendable {
    /// In `canonicalUnit`.
    let values: [Double]
    let canonicalUnit: PhysicalQuantityUnitTag
    let semantics: MeasurementColumnSemantics
    let rawLabel: String?
    let sourceColumnIndex: Int
    let sourceUnit: PhysicalQuantityUnitTag?
}

extension ResolvedMeasurement {
    var isSemanticallyMapped: Bool { table.isSemanticallyMapped }

    /// The confirmed amplitude convention of a context condition, as saved with this Dataset.
    func conditionAmplitudeBasis(_ condition: String) -> AmplitudeBasis? {
        guard case let .standardized(dataset) = table,
              let profile = try? JSONDecoder().decode(
                  MeasurementMappingProfile.self, from: Data(dataset.mappingProvenance.profileSnapshotJSON.utf8)
              ) else { return nil }
        return profile.conditionAmplitudeBasis?[condition]
    }

    /// Every column with this meaning that the owning Sample may consume; may be empty.
    func matchingColumns(_ query: SemanticColumnQuery) throws -> [ResolvedSemanticColumn] {
        guard case let .standardized(dataset) = table else {
            throw SemanticColumnLookupError.unmappedDataset(datasetID: identity.datasetID)
        }
        let confirmed = Set(effectiveChannels?.map(\.id) ?? [])
        if let channel = query.channelID, !confirmed.contains(channel) {
            throw SemanticColumnLookupError.channelNotConfirmed(channelID: channel)
        }
        return try dataset.columns.compactMap { column in
            guard let semantics = column.semantics, MeasurementMappingValidator.matches(
                semantics, quantity: query.quantity, role: query.role, harmonic: query.harmonic, component: query.component
            ), query.valueOrigin == nil || semantics.valueOrigin == query.valueOrigin else { return nil }
            let slot = semantics.channelSlot
            // Common axes serve every channel; a device signal needs its channel confirmed.
            let isCommonAxis = slot == measurementFileChannelID && !semantics.isSampleSignal
            guard isCommonAxis || (confirmed.contains(slot) && (query.channelID == nil || query.channelID == slot)) else { return nil }
            if semantics.harmonic == .unknown { throw SemanticColumnLookupError.unconfirmedHarmonic(semantics.quantity) }
            if semantics.needsAmplitudeBasis, semantics.amplitudeBasis == nil {
                throw SemanticColumnLookupError.missingAmplitudeBasis(semantics.quantity)
            }
            return ResolvedSemanticColumn(
                values: column.values, canonicalUnit: column.valueUnit, semantics: semantics, rawLabel: column.rawLabel,
                sourceColumnIndex: column.sourceColumnIndex, sourceUnit: column.sourceUnit
            )
        }
    }

    func requireUniqueColumn(_ query: SemanticColumnQuery) throws -> ResolvedSemanticColumn {
        let matches = try matchingColumns(query)
        guard let first = matches.first else { throw SemanticColumnLookupError.missingColumn(query) }
        guard matches.count == 1 else { throw SemanticColumnLookupError.ambiguousColumn(query, matchCount: matches.count) }
        return first
    }
}
