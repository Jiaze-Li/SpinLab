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

    /// The one text every analysis shows for a failed lookup.
    var reason: String {
        switch self {
        case .unmappedDataset: return "this file has no mapped scientific meaning yet; use Correct Data in the Library to map it"
        case let .missingColumn(query): return "the data has no '\(query.quantity.rawValue)' column for this analysis"
        case let .ambiguousColumn(query, count): return "\(count) columns could be '\(query.quantity.rawValue)'; none is picked"
        case let .channelNotConfirmed(channel): return "channel \(channel) is not confirmed for this Sample"
        case let .missingAmplitudeBasis(quantity): return "the amplitude convention of '\(quantity.rawValue)' is not confirmed"
        case let .unconfirmedHarmonic(quantity): return "the harmonic of '\(quantity.rawValue)' is not confirmed"
        }
    }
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

    /// The columns with this meaning on channels that are not confirmed for the owning Sample. `matchingColumns` leaves
    /// them out, so a signal found only here is waiting for a confirmation, not missing from the file.
    func columnsOnUnconfirmedChannels(_ query: SemanticColumnQuery) -> [MeasurementColumnSemantics] {
        guard case let .standardized(dataset) = table else { return [] }
        let confirmed = Set(effectiveChannels?.map(\.id) ?? [])
        return dataset.columns.compactMap(\.semantics).filter {
            !confirmed.contains($0.channelSlot) && $0.isSampleSignal && MeasurementMappingValidator.matches(
                $0, quantity: query.quantity, role: query.role, harmonic: query.harmonic, component: query.component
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
