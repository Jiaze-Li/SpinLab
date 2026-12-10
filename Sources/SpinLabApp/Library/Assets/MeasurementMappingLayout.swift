import Foundation
import SpinLabDomain

// MARK: - Task 11 P2b A0 — one level of shared instrument layout (design-11-p2 §0.3)
//
// A layout states verified facts of one instrument output: how its columns are found, their source
// units, value origin and which other columns are known to be irrelevant. A profile that references
// it states only what the experiment means. The loader expands the pair into an ordinary complete
// `MeasurementMappingProfile`, so nothing downstream (hash, snapshot, Selector, Standardizer) can
// tell the two spellings apart. No inheritance, overrides or composition: a fact the layout owns has
// no field in the referencing profile, and the unknown-key check refuses one that is written anyway.

struct MeasurementInstrumentLayout: Codable, Equatable, Sendable {
    struct Column: Codable, Equatable, Sendable {
        var id: String
        var match: MeasurementMappingProfile.ColumnMatch
        /// Exactly one of `quantity` and `quantityChoices`: a reading whose role the experiment
        /// decides (a bridge resistance) only lists what it may be.
        var quantity: PhysicalQuantityID?
        var quantityChoices: [PhysicalQuantityID]?
        var sourceUnit: String
        var valueOrigin: SignalValueOrigin
    }

    struct ChannelTemplates: Codable, Equatable, Sendable {
        var bridgeColumnTemplate: String?
        var excitationColumnTemplate: String?
    }

    var id: String
    var version: Int
    var containerFormat: String
    var requiredRawLabels: [String]?
    var channelTemplates: ChannelTemplates?
    var columns: [Column]
    var knownAuxiliaryRawLabels: [String]?
    var knownAuxiliaryTemplates: [String]?
}

/// The experiment half of a profile written against a layout.
struct MeasurementLayoutProfile: Codable, Equatable, Sendable {
    struct Reference: Codable, Equatable, Sendable {
        var id: String
        /// Pinned, so that changing a layout forces every referencing profile to be revisited and
        /// its own `version` raised.
        var version: Int
    }

    struct Applicability: Codable, Equatable, Sendable {
        var requiredWorkflowID: String
        var firstColumnHeaderName: String?
        var expectedDataColumnCount: Int?
        var requiredRawLabels: [String]?
        var requiredFilenameTokens: [String]?
        var excludedFilenameTokens: [String]?
        var headerSignatureHash: String?
    }

    struct ChannelBinding: Codable, Equatable, Sendable {
        var mode: String
    }

    struct Column: Codable, Equatable, Sendable {
        var column: String
        /// Only for a layout column that lists `quantityChoices`.
        var quantity: PhysicalQuantityID?
        var role: SignalRole?
        var harmonic: HarmonicSpec
        var component: SignalComponent?
        var amplitudeBasis: AmplitudeBasis?
        var channelSlot: String
        var required: Bool
        var missingValuePolicy: String?
    }

    var id: String
    var version: Int
    var displayName: String
    var deviceScope: MeasurementDeviceScope
    var layout: Reference
    var applicability: Applicability
    var channelBinding: ChannelBinding?
    var columnMappings: [Column]
    var requiredSignals: [MeasurementMappingProfile.SignalRequirement]
    var requiredContext: [String]?
    var consistencyChecks: [MeasurementMappingProfile.ConsistencyCheck]?
    var undeclaredColumnPolicy: String
    /// Added after the layout's lists; repeating a layout entry is refused.
    var knownAuxiliaryRawLabels: [String]?
    var knownAuxiliaryTemplates: [String]?
    var conditionAmplitudeBasis: [String: AmplitudeBasis]?
    var datasetPerChannel: Bool?
}

/// One entry of the Mapping Book as written: complete, or against a layout.
enum MeasurementMappingEntry: Codable, Sendable {
    case complete(MeasurementMappingProfile)
    case layered(MeasurementLayoutProfile)

    private enum Probe: String, CodingKey { case layout }

    init(from decoder: Decoder) throws {
        if try decoder.container(keyedBy: Probe.self).contains(.layout) {
            self = .layered(try MeasurementLayoutProfile(from: decoder))
        } else {
            self = .complete(try MeasurementMappingProfile(from: decoder))
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case let .complete(profile): try profile.encode(to: encoder)
        case let .layered(profile): try profile.encode(to: encoder)
        }
    }
}

enum MeasurementLayoutExpander {
    struct Refusal: Error { let detail: String }

    static func validatedLayouts(_ layouts: [MeasurementInstrumentLayout]) throws -> [String: MeasurementInstrumentLayout] {
        var result: [String: MeasurementInstrumentLayout] = [:]
        for layout in layouts {
            if let problem = problem(in: layout) { throw Refusal(detail: "layout '\(layout.id)': \(problem)") }
            guard result.updateValue(layout, forKey: layout.id) == nil else { throw Refusal(detail: "duplicate layout id '\(layout.id)'") }
        }
        return result
    }

    private static func problem(in layout: MeasurementInstrumentLayout) -> String? {
        if layout.id.trimmingCharacters(in: .whitespaces).isEmpty { return "empty id" }
        if layout.version < 1 { return "version starts at 1" }
        if MeasurementFileFormat(rawValue: layout.containerFormat) == nil { return "unknown containerFormat '\(layout.containerFormat)'" }
        if layout.columns.isEmpty { return "no columns" }
        var ids: Set<String> = []
        var matches: [MeasurementMappingProfile.ColumnMatch] = []
        for column in layout.columns {
            if !ids.insert(column.id).inserted { return "duplicate column id '\(column.id)'" }
            if matches.contains(column.match) { return "column '\(column.id)' finds the same source column as another one" }
            matches.append(column.match)
            if (column.quantity == nil) == (column.quantityChoices == nil) {
                return "column '\(column.id)' needs exactly one of quantity and quantityChoices"
            }
            let quantities = column.quantityChoices ?? column.quantity.map { [$0] } ?? []
            if quantities.isEmpty { return "column '\(column.id)' has no quantity choice" }
            guard let unit = PhysicalQuantityUnitTag.typedUnit(column.sourceUnit) else { return "unknown unit '\(column.sourceUnit)'" }
            let family = MeasurementUnitCatalog.family(of: unit)
            if let wrong = quantities.first(where: { PhysicalQuantityRegistry.entry(for: $0).unitFamily != family }) {
                return "unit '\(column.sourceUnit)' does not measure '\(wrong.rawValue)'"
            }
        }
        return nil
    }

    /// Deterministic: layout entries first, in their written order, then the profile's own.
    static func expand(
        _ profile: MeasurementLayoutProfile, layouts: [String: MeasurementInstrumentLayout]
    ) throws -> MeasurementMappingProfile {
        func refuse(_ detail: String) -> Refusal { Refusal(detail: "profile '\(profile.id)': \(detail)") }
        guard let layout = layouts[profile.layout.id] else { throw refuse("unknown layout '\(profile.layout.id)'") }
        guard layout.version == profile.layout.version else {
            throw refuse("layout '\(layout.id)' is version \(layout.version), the profile was written for \(profile.layout.version)")
        }
        var used: Set<String> = []
        let mappings = try profile.columnMappings.map { reference -> MeasurementMappingProfile.ColumnMapping in
            guard let column = layout.columns.first(where: { $0.id == reference.column }) else {
                throw refuse("layout '\(layout.id)' has no column '\(reference.column)'")
            }
            guard used.insert(column.id).inserted else { throw refuse("column '\(column.id)' is referenced twice") }
            let quantity: PhysicalQuantityID
            if let fixed = column.quantity {
                guard reference.quantity == nil else { throw refuse("the quantity of column '\(column.id)' belongs to the layout") }
                quantity = fixed
            } else {
                guard let chosen = reference.quantity, column.quantityChoices?.contains(chosen) == true else {
                    let choices = (column.quantityChoices ?? []).map(\.rawValue).joined(separator: ", ")
                    throw refuse("column '\(column.id)' needs a quantity among \(choices)")
                }
                quantity = chosen
            }
            return MeasurementMappingProfile.ColumnMapping(
                match: column.match, quantity: quantity, sourceUnit: column.sourceUnit, role: reference.role,
                harmonic: reference.harmonic, component: reference.component, amplitudeBasis: reference.amplitudeBasis,
                valueOrigin: column.valueOrigin, channelSlot: reference.channelSlot, required: reference.required,
                missingValuePolicy: reference.missingValuePolicy
            )
        }
        func joined(_ shared: [String]?, _ own: [String]?, _ what: String) throws -> [String]? {
            guard shared != nil || own != nil else { return nil }
            let all = (shared ?? []) + (own ?? [])
            guard Set(all).count == all.count else { throw refuse("\(what) repeats an entry of layout '\(layout.id)'") }
            return all
        }
        let rules = profile.applicability
        return MeasurementMappingProfile(
            id: profile.id, version: profile.version, displayName: profile.displayName, deviceScope: profile.deviceScope,
            applicability: MeasurementMappingProfile.Applicability(
                containerFormat: layout.containerFormat, requiredWorkflowID: rules.requiredWorkflowID,
                firstColumnHeaderName: rules.firstColumnHeaderName, expectedDataColumnCount: rules.expectedDataColumnCount,
                requiredRawLabels: try joined(layout.requiredRawLabels, rules.requiredRawLabels, "requiredRawLabels"),
                requiredFilenameTokens: rules.requiredFilenameTokens, excludedFilenameTokens: rules.excludedFilenameTokens,
                headerSignatureHash: rules.headerSignatureHash
            ),
            channelBinding: profile.channelBinding.map {
                MeasurementMappingProfile.ChannelBinding(
                    mode: $0.mode, bridgeColumnTemplate: layout.channelTemplates?.bridgeColumnTemplate,
                    excitationColumnTemplate: layout.channelTemplates?.excitationColumnTemplate
                )
            },
            columnMappings: mappings, requiredSignals: profile.requiredSignals, requiredContext: profile.requiredContext,
            consistencyChecks: profile.consistencyChecks, undeclaredColumnPolicy: profile.undeclaredColumnPolicy,
            knownAuxiliaryRawLabels: try joined(layout.knownAuxiliaryRawLabels, profile.knownAuxiliaryRawLabels, "knownAuxiliaryRawLabels"),
            knownAuxiliaryTemplates: try joined(layout.knownAuxiliaryTemplates, profile.knownAuxiliaryTemplates, "knownAuxiliaryTemplates"),
            conditionAmplitudeBasis: profile.conditionAmplitudeBasis, datasetPerChannel: profile.datasetPerChannel
        )
    }
}
