import CryptoKit
import Foundation
import SpinLabDomain

// MARK: - Task 11 P2a — Mapping Book (`measurement_mappings.json`, design-11-p2 §3.1)
//
// One file in the Rules Book, no inheritance, scoring or expressions. A profile is written complete,
// or (schema 2) against one instrument layout that the loader expands into the same complete form.
// Any problem refuses the whole book (fail closed); nothing here guesses from values.

struct MeasurementMappingProfile: Codable, Equatable, Sendable {
    struct Applicability: Codable, Equatable, Sendable {
        var containerFormat: String
        var requiredWorkflowID: String
        var firstColumnHeaderName: String?
        var expectedDataColumnCount: Int?
        var requiredRawLabels: [String]?
        var requiredFilenameTokens: [String]?
        var excludedFilenameTokens: [String]?
        /// SHA-256 of the file's column names joined by newlines.
        var headerSignatureHash: String?
    }

    struct ChannelBinding: Codable, Equatable, Sendable {
        var mode: String
        var bridgeColumnTemplate: String?
        var excitationColumnTemplate: String?
    }

    /// Exactly one way of finding the column: `rawLabel`, `bridgeTemplate`, `instrumentTemplate`,
    /// `stableSourceKey`, or `sourceColumnIndex` (optionally verified against the declared column name
    /// at that index). `instrumentTemplate` (Task 11 P5a) holds `{N}` and is expanded once for every
    /// instrument number that appears in the file's own column names.
    struct ColumnMatch: Codable, Equatable, Sendable {
        var rawLabel: String?
        var bridgeTemplate: String?
        var instrumentTemplate: String? = nil
        var stableSourceKey: String?
        var sourceColumnIndex: Int?
        var declaredColumnName: String?
    }

    struct ColumnMapping: Codable, Equatable, Sendable {
        var match: ColumnMatch
        var quantity: PhysicalQuantityID
        var sourceUnit: String
        var role: SignalRole?
        var harmonic: HarmonicSpec
        var component: SignalComponent?
        var amplitudeBasis: AmplitudeBasis?
        var valueOrigin: SignalValueOrigin
        var channelSlot: String
        var required: Bool
        /// `keepAligned` (default): missing rows stay as NaN in place. `requireComplete`: refuse.
        var missingValuePolicy: String?
        /// Task 11 P5a: the lock-in harmonic is read from this column of the same instrument
        /// (`{N}` as in `match.instrumentTemplate`) in every Dataset: it must hold one positive
        /// whole number. The profile's own `harmonic` is then the placeholder `unknown`.
        var harmonicFromColumn: String? = nil
    }

    struct SignalRequirement: Codable, Equatable, Sendable {
        var quantity: PhysicalQuantityID
        var role: SignalRole?
        var harmonic: HarmonicSpec?
        var component: SignalComponent?
        /// `file` or `perConfirmedChannel`.
        var scope: String
    }

    struct SignalReference: Codable, Equatable, Sendable {
        var quantity: PhysicalQuantityID
        var role: SignalRole?
        var harmonic: HarmonicSpec?
        var component: SignalComponent?
    }

    /// The one supported check: a resistance column must equal voltage / current within a tolerance.
    struct ConsistencyCheck: Codable, Equatable, Sendable {
        var kind: String
        var resistance: SignalReference
        var voltage: SignalReference
        var current: SignalReference
        var relativeTolerance: Double
    }

    /// A column the file implies but does not record, computed during standardization so every source
    /// format of a workflow carries the same required columns. Only fixed conversions without any
    /// choice belong here; the one kind is excitation current = in-phase voltage / resistance.
    struct DerivedColumn: Codable, Equatable, Sendable {
        var kind: String
        var voltage: SignalReference?
        var resistance: SignalReference?

        /// The excitation current this gives: `currentFromVoltageOverResistance` yields RMS `V / R`;
        /// `currentFromContextCondition` carries the confirmed current condition with its declared basis.
        func resolvedSemantics(conditionAmplitudeBasis: [String: AmplitudeBasis]?) -> MeasurementColumnSemantics {
            if kind == MeasurementMappingProfile.currentFromContextKind {
                let basis = conditionAmplitudeBasis?[BuiltInConditionID.current]
                return MeasurementColumnSemantics(
                    quantity: .current, role: .excitation, harmonic: basis == .dc ? .dc : .order(1), component: nil,
                    amplitudeBasis: basis, valueOrigin: .setpoint, channelSlot: measurementFileChannelID
                )
            }
            return MeasurementColumnSemantics(
                quantity: .current, role: .excitation, harmonic: voltage?.harmonic ?? .unknown, component: nil,
                amplitudeBasis: .rms, valueOrigin: .instrumentComputed, channelSlot: measurementFileChannelID
            )
        }
    }

    var id: String
    var version: Int
    var displayName: String
    var deviceScope: MeasurementDeviceScope
    var applicability: Applicability
    var channelBinding: ChannelBinding?
    var columnMappings: [ColumnMapping]
    var requiredSignals: [SignalRequirement]
    var requiredContext: [String]?
    var consistencyChecks: [ConsistencyCheck]?
    /// `reject` or `allowDeclaredAuxiliary`.
    var undeclaredColumnPolicy: String
    var knownAuxiliaryRawLabels: [String]?
    var knownAuxiliaryTemplates: [String]?
    /// Confirmed amplitude convention of a current or voltage *context condition* (for example a
    /// lock-in current written in the file name). It travels with the Dataset in the profile
    /// snapshot; nothing converts it.
    var conditionAmplitudeBasis: [String: AmplitudeBasis]? = nil
    /// Task 11 P5a: numeric columns whose value combination names a Dataset. The Source is cut into one
    /// Dataset per combination, each a contiguous run of rows (see `MeasurementStandardizer.standardizeAll`).
    /// Changing it changes the profile, so its `version` must be raised.
    var sliceBy: [String]? = nil
    /// Task 11 P5a: never chosen by automatic selection; only a manual or recorded choice names it.
    var explicitOnly: Bool? = nil
    /// specs/03 K7: the channels of the file are independent signals, so each becomes its own Dataset
    /// (see `MeasurementStandardizer.standardizeChannels`). Changing it needs a higher `version`.
    var datasetPerChannel: Bool? = nil
    var derivedColumns: [DerivedColumn]? = nil
    /// Columns at or above this index are kept unmapped and ignored by matching/undeclared checks (e.g. 21-column LVM Zurich columns 11..20).
    var ignoreColumnsFromIndex: Int? = nil

    static let channelPlaceholder = "{N}"
    /// Auxiliary entry meaning "bridge columns of the binding template whose channel is not confirmed".
    static let unconfirmedBridgeResistance = "UnconfirmedBridgeResistance"
    static let ratioCheckKind = "resistanceMatchesVoltageOverCurrent"
    static let currentFromRatioKind = "currentFromVoltageOverResistance"
    static let currentFromContextKind = "currentFromContextCondition"

    /// Canonical encoding: the persisted snapshot and the content hash are made from it.
    func canonicalJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    func contentHash() throws -> String { AssetHashing.sha256Hex(Data(try canonicalJSON().utf8)) }
}

struct MeasurementMappingBook: Equatable, Sendable {
    static let schemaVersion = 1
    /// The version a book that declares instrument layouts must use; older builds refuse it.
    static let layeredSchemaVersion = 2
    static let fileName = "measurement_mappings.json"
    let profiles: [MeasurementMappingProfile]
}

enum MeasurementMappingBookLoad: Sendable {
    case loaded(MeasurementMappingBook)
    /// `code` is `mapping_book_unavailable`, `mapping_book_corrupt` or `mapping_invalid`.
    case failed(code: String, detail: String)

    var book: MeasurementMappingBook? {
        if case let .loaded(book) = self { return book }
        return nil
    }
}

enum MeasurementMappingBookLoader {
    private struct File: Codable {
        var schemaVersion: Int
        var layouts: [MeasurementInstrumentLayout]?
        var profiles: [MeasurementMappingEntry]
    }

    /// Reads the file every time, so an edit applies to the next standardization.
    static func load(configDirectoryURL: URL?) -> MeasurementMappingBookLoad {
        guard let configDirectoryURL else {
            return .failed(code: "mapping_book_unavailable", detail: "no Rules Book is configured")
        }
        let url = configDirectoryURL.appendingPathComponent(MeasurementMappingBook.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failed(code: "mapping_book_unavailable", detail: "\(MeasurementMappingBook.fileName) is not in the Rules Book")
        }
        do {
            return decode(try Data(contentsOf: url))
        } catch {
            return .failed(code: "mapping_book_unavailable", detail: "the file cannot be read: \(error.localizedDescription)")
        }
    }

    static func decode(_ data: Data) -> MeasurementMappingBookLoad {
        let file: File
        do {
            file = try JSONDecoder().decode(File.self, from: data)
            // A misspelled key must not silently widen or weaken a profile.
            let original = try JSONSerialization.jsonObject(with: data)
            let known = try JSONSerialization.jsonObject(with: JSONEncoder().encode(file))
            if let path = unknownKey(in: original, comparedTo: known, path: "") {
                return .failed(code: "mapping_book_corrupt", detail: "unknown key '\(path)'")
            }
        } catch {
            return .failed(code: "mapping_book_corrupt", detail: String(describing: error))
        }
        let layered = file.layouts != nil || file.profiles.contains { if case .layered = $0 { true } else { false } }
        let expected = layered ? MeasurementMappingBook.layeredSchemaVersion : MeasurementMappingBook.schemaVersion
        guard file.schemaVersion == expected else {
            return .failed(code: "mapping_book_corrupt", detail: "unsupported schemaVersion \(file.schemaVersion)")
        }
        var profiles: [MeasurementMappingProfile] = []
        do {
            let layouts = try MeasurementLayoutExpander.validatedLayouts(file.layouts ?? [])
            profiles = try file.profiles.map {
                switch $0 {
                case let .complete(profile): profile
                case let .layered(profile): try MeasurementLayoutExpander.expand(profile, layouts: layouts)
                }
            }
        } catch let refusal as MeasurementLayoutExpander.Refusal {
            return .failed(code: "mapping_invalid", detail: refusal.detail)
        } catch {
            return .failed(code: "mapping_invalid", detail: String(describing: error))
        }
        var seen: Set<String> = []
        for profile in profiles {
            guard seen.insert(profile.id).inserted else {
                return .failed(code: "mapping_invalid", detail: "duplicate profile id '\(profile.id)'")
            }
            if let problem = MeasurementMappingValidator.problem(in: profile) {
                return .failed(code: "mapping_invalid", detail: "profile '\(profile.id)': \(problem)")
            }
        }
        return .loaded(MeasurementMappingBook(profiles: profiles))
    }

    private static func unknownKey(in original: Any, comparedTo known: Any, path: String) -> String? {
        if let object = original as? [String: Any], let reference = known as? [String: Any] {
            for (key, value) in object.sorted(by: { $0.key < $1.key }) {
                guard let counterpart = reference[key] else {
                    if value is NSNull { continue }
                    return path + key
                }
                if let found = unknownKey(in: value, comparedTo: counterpart, path: path + key + ".") { return found }
            }
        } else if let list = original as? [Any], let reference = known as? [Any] {
            for (value, counterpart) in zip(list, reference) {
                if let found = unknownKey(in: value, comparedTo: counterpart, path: path) { return found }
            }
        }
        return nil
    }
}

enum MeasurementMappingValidator {
    static func semantics(of mapping: MeasurementMappingProfile.ColumnMapping, channelSlot: String) -> MeasurementColumnSemantics {
        MeasurementColumnSemantics(
            quantity: mapping.quantity, role: mapping.role, harmonic: mapping.harmonic, component: mapping.component,
            amplitudeBasis: mapping.amplitudeBasis, valueOrigin: mapping.valueOrigin, channelSlot: channelSlot
        )
    }

    static func matches(
        _ semantics: MeasurementColumnSemantics, quantity: PhysicalQuantityID, role: SignalRole?,
        harmonic: HarmonicSpec?, component: SignalComponent?
    ) -> Bool {
        semantics.quantity == quantity && (role == nil || semantics.role == role)
            && (harmonic == nil || semantics.harmonic == harmonic)
            // A phase is an angle, not an amplitude: it is only found by asking for it.
            && (component == nil ? semantics.component != .theta : semantics.component == component)
    }

    static func problem(in profile: MeasurementMappingProfile) -> String? {
        let placeholder = MeasurementMappingProfile.channelPlaceholder
        if profile.id.trimmingCharacters(in: .whitespaces).isEmpty { return "empty id" }
        if profile.version < 1 { return "version starts at 1" }
        if MeasurementFileFormat(rawValue: profile.applicability.containerFormat) == nil {
            return "unknown containerFormat '\(profile.applicability.containerFormat)'"
        }
        if profile.applicability.requiredWorkflowID.trimmingCharacters(in: .whitespaces).isEmpty { return "requiredWorkflowID is empty" }
        if profile.columnMappings.isEmpty { return "no column mappings" }
        if profile.requiredSignals.isEmpty { return "no required signals" }
        if !["reject", "allowDeclaredAuxiliary"].contains(profile.undeclaredColumnPolicy) {
            return "unknown undeclaredColumnPolicy '\(profile.undeclaredColumnPolicy)'"
        }
        if let binding = profile.channelBinding {
            if !["templatePerConfirmedChannel", "fixed", "singleDevice"].contains(binding.mode) { return "unknown channelBinding mode" }
            for template in [binding.bridgeColumnTemplate, binding.excitationColumnTemplate].compactMap({ $0 })
            where !template.contains(placeholder) {
                return "channel template '\(template)' has no \(placeholder)"
            }
        }
        if profile.knownAuxiliaryTemplates?.contains(MeasurementMappingProfile.unconfirmedBridgeResistance) == true,
           profile.channelBinding?.bridgeColumnTemplate == nil {
            return "\(MeasurementMappingProfile.unconfirmedBridgeResistance) needs channelBinding.bridgeColumnTemplate"
        }
        if profile.datasetPerChannel == true, profile.deviceScope != .channelScoped || profile.sliceBy != nil {
            return "datasetPerChannel is only for channelScoped profiles without sliceBy"
        }
        if let slice = profile.sliceBy {
            if slice.isEmpty || slice.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) { return "sliceBy names no column or an empty name" }
            if Set(slice).count != slice.count { return "sliceBy repeats a column" }
        }
        var candidates: [MeasurementColumnSemantics] = []
        /// Mappings whose harmonic is read from the file: any harmonic of theirs satisfies a requirement.
        var dynamicCandidates: [MeasurementColumnSemantics] = []
        for mapping in profile.columnMappings {
            let match = mapping.match
            let ways = [
                match.rawLabel != nil, match.bridgeTemplate != nil, match.instrumentTemplate != nil,
                match.stableSourceKey != nil, match.sourceColumnIndex != nil
            ]
            if ways.filter({ $0 }).count != 1 { return "a column match needs exactly one of rawLabel, bridgeTemplate, instrumentTemplate, stableSourceKey, sourceColumnIndex" }
            if let template = match.instrumentTemplate {
                if !template.contains(placeholder) { return "instrumentTemplate '\(template)' has no \(placeholder)" }
                if profile.deviceScope != .singleDevice || mapping.channelSlot != measurementFileChannelID {
                    return "instrument templates are only for singleDevice profiles on channelSlot 'file'"
                }
            }
            if let column = mapping.harmonicFromColumn {
                if match.instrumentTemplate == nil { return "harmonicFromColumn needs an instrumentTemplate" }
                if !column.contains(placeholder) { return "harmonicFromColumn '\(column)' has no \(placeholder)" }
                if mapping.harmonic != .unknown { return "a mapping with harmonicFromColumn writes the harmonic 'unknown'; the file decides" }
            }
            if match.declaredColumnName != nil, match.sourceColumnIndex == nil { return "declaredColumnName needs sourceColumnIndex" }
            let isTemplate = mapping.channelSlot == "ch" + placeholder
            if let template = match.bridgeTemplate {
                if !template.contains(placeholder) || !isTemplate { return "a bridgeTemplate needs channelSlot 'ch\(placeholder)'" }
                if profile.deviceScope != .channelScoped { return "bridge templates are only for channelScoped profiles" }
            } else if isTemplate {
                return "channelSlot 'ch\(placeholder)' needs a bridgeTemplate"
            }
            let semantics = semantics(of: mapping, channelSlot: isTemplate ? "ch1" : mapping.channelSlot)
            if let violation = semantics.violation { return violation }
            guard let unit = PhysicalQuantityUnitTag.typedUnit(mapping.sourceUnit) else { return "unknown unit '\(mapping.sourceUnit)'" }
            if MeasurementUnitCatalog.family(of: unit) != semantics.unitFamily {
                return "unit '\(mapping.sourceUnit)' does not measure '\(mapping.quantity.rawValue)'"
            }
            if profile.deviceScope == .singleDevice, mapping.channelSlot != measurementFileChannelID {
                return "a singleDevice profile only uses channelSlot 'file'"
            }
            if profile.deviceScope == .channelScoped, mapping.channelSlot == measurementFileChannelID, semantics.isSampleSignal {
                return "a channelScoped profile cannot put the sample signal '\(mapping.quantity.rawValue)' on 'file'"
            }
            if let policy = mapping.missingValuePolicy, !["keepAligned", "requireComplete"].contains(policy) {
                return "unknown missingValuePolicy '\(policy)'"
            }
            if mapping.harmonicFromColumn != nil {
                dynamicCandidates.append(semantics)
                continue
            }
            if mapping.required, let problem = unconfirmed(semantics) { return problem }
            candidates.append(semantics)
        }
        for key in (profile.conditionAmplitudeBasis ?? [:]).keys where !["current", "voltage"].contains(key) {
            return "conditionAmplitudeBasis only describes 'current' or 'voltage', not '\(key)'"
        }
        if let limit = profile.ignoreColumnsFromIndex, limit < 0 {
            return "ignoreColumnsFromIndex must be non-negative"
        }
        for derived in profile.derivedColumns ?? [] {
            if profile.deviceScope != .singleDevice { return "derived columns are only for singleDevice profiles" }
            if derived.kind == MeasurementMappingProfile.currentFromContextKind {
                if derived.voltage != nil || derived.resistance != nil {
                    return "currentFromContextCondition takes no voltage or resistance reference"
                }
                guard (profile.requiredContext ?? []).contains(BuiltInConditionID.current) else {
                    return "currentFromContextCondition needs 'current' in requiredContext"
                }
                guard profile.conditionAmplitudeBasis?[BuiltInConditionID.current] != nil else {
                    return "currentFromContextCondition needs conditionAmplitudeBasis['current']"
                }
            } else if derived.kind == MeasurementMappingProfile.currentFromRatioKind {
                guard let voltageRef = derived.voltage, let resistanceRef = derived.resistance else {
                    return "currentFromVoltageOverResistance needs voltage and resistance references"
                }
                for (reference, family) in [(voltageRef, PhysicalQuantityUnitFamily.voltage), (resistanceRef, .resistance)] {
                    if PhysicalQuantityRegistry.unitFamily(for: reference.quantity) != family { return "derived column uses the wrong quantity" }
                    if let problem = referenceProblem(reference, in: candidates) { return problem }
                }
                let voltage = candidates.filter {
                    matches($0, quantity: voltageRef.quantity, role: voltageRef.role, harmonic: voltageRef.harmonic, component: voltageRef.component)
                }
                if Set(voltage.map(\.amplitudeBasis)) != [.rms] { return "a current is only derived from an rms voltage" }
            } else {
                return "unknown derived column '\(derived.kind)'"
            }
            let derivedSemantics = derived.resolvedSemantics(conditionAmplitudeBasis: profile.conditionAmplitudeBasis)
            if let violation = derivedSemantics.violation { return violation }
            candidates.append(derivedSemantics)
        }
        for requirement in profile.requiredSignals {
            if !["file", "perConfirmedChannel"].contains(requirement.scope) { return "unknown signal scope '\(requirement.scope)'" }
            let reference = MeasurementMappingProfile.SignalReference(
                quantity: requirement.quantity, role: requirement.role, harmonic: requirement.harmonic, component: requirement.component
            )
            if let problem = referenceProblem(reference, in: candidates, dynamic: dynamicCandidates) { return problem }
        }
        for check in profile.consistencyChecks ?? [] {
            if check.kind != MeasurementMappingProfile.ratioCheckKind { return "unknown consistency check '\(check.kind)'" }
            if !(check.relativeTolerance > 0) { return "relativeTolerance must be positive" }
            let families: [(MeasurementMappingProfile.SignalReference, PhysicalQuantityUnitFamily)] =
                [(check.resistance, .resistance), (check.voltage, .voltage), (check.current, .current)]
            for (reference, family) in families {
                if PhysicalQuantityRegistry.unitFamily(for: reference.quantity) != family { return "consistency check uses the wrong quantity" }
                if let problem = referenceProblem(reference, in: candidates) { return problem }
            }
            let bases = [check.voltage, check.current].map { reference in
                Set(candidates.filter { matches($0, quantity: reference.quantity, role: reference.role, harmonic: reference.harmonic, component: reference.component) }
                    .compactMap(\.amplitudeBasis))
            }
            if bases[0] != bases[1] || bases[0].count != 1 { return "a consistency check needs one common amplitude basis; peak and RMS are never converted" }
        }
        return nil
    }

    private static func referenceProblem(
        _ reference: MeasurementMappingProfile.SignalReference, in candidates: [MeasurementColumnSemantics],
        dynamic: [MeasurementColumnSemantics] = []
    ) -> String? {
        if dynamic.contains(where: {
            matches($0, quantity: reference.quantity, role: reference.role, harmonic: nil, component: reference.component)
        }) { return nil }
        let matched = candidates.filter {
            matches($0, quantity: reference.quantity, role: reference.role, harmonic: reference.harmonic, component: reference.component)
        }
        if matched.isEmpty { return "no column mapping provides '\(reference.quantity.rawValue)'" }
        return matched.lazy.compactMap(unconfirmed).first
    }

    /// A signal that is needed for conversion must have its meaning confirmed.
    private static func unconfirmed(_ semantics: MeasurementColumnSemantics) -> String? {
        if semantics.harmonic == .unknown { return "required signal '\(semantics.quantity.rawValue)' has an unconfirmed harmonic" }
        if semantics.needsAmplitudeBasis, semantics.amplitudeBasis == nil {
            return "required signal '\(semantics.quantity.rawValue)' has no amplitude basis"
        }
        return nil
    }
}
