import Foundation
import SpinLabDomain

// MARK: - Task 11 P2a — deterministic Selector and one-pass Standardizer (design-11-p2 §3.2)
//
// Pure functions: no Library, no file access. Every refusal is a typed `StandardizationRejected`;
// no partial Dataset, no value filling, no substitute channel. The only computed columns are the fixed,
// choice-free ones a profile declares (`derivedColumns`); anything that needs a choice is analysis.

/// The confirmed facts a mapping may use. `fallback` and `unknown` values never get in.
struct MeasurementMappingContext: Equatable, Sendable {
    var workflowID: String?
    var conditions: [String: ContextConditionValue]
    var effectiveChannels: [EffectiveChannel]?

    init(record: SourceContextRecord?, effectiveChannels: [EffectiveChannel]?) {
        workflowID = record.flatMap { $0.workflowOrigin.isScientificFact ? $0.workflowID : nil }
        conditions = (record?.conditions ?? [:]).filter { $0.value.origin.isScientificFact }
        self.effectiveChannels = effectiveChannels.flatMap { $0.isEmpty ? nil : $0.sorted { $0.id < $1.id } }
    }

    private struct Digest: Encodable {
        let workflowID: String?
        let conditions: [String: ContextConditionValue]
        let effectiveChannels: [EffectiveChannel]?
    }

    /// Measurement time is deliberately not part of the digest: it never changes how values are read.
    func digest() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return AssetHashing.sha256Hex(try encoder.encode(Digest(
            workflowID: workflowID.map(WorkflowKey.normalized), conditions: conditions, effectiveChannels: effectiveChannels
        )))
    }
}

enum MeasurementMappingSelector {
    /// A file with a header and no data row never becomes a Dataset: the Source stays Source-only.
    /// The one place for this rule; the faithful route (`MeasurementTableAdapterSupport.item`) and the
    /// mapped route (`preflight`) both call it.
    static func requireDataRows(_ measurement: LoadedMeasurement) throws {
        guard measurement.rowCount > 0 else {
            throw StandardizationRejected(code: "no_data_rows", detail: "the file has a header but no data rows")
        }
    }

    /// Parser findings no longer refuse a table (#936); only header-only files stay refused.
    static func preflight(_ measurement: LoadedMeasurement) throws {
        try requireDataRows(measurement)
    }

    /// Exactly one applicable profile, or a refusal. `requestedProfileID` is the manual choice; it
    /// passes the same applicability test.
    static func select(
        book: MeasurementMappingBook, measurement: LoadedMeasurement, originalFileName: String,
        filenameRules: FilenameRuleSet?, context: MeasurementMappingContext, requestedProfileID: String?
    ) throws -> MeasurementMappingProfile {
        let applies = try applicability(
            book: book, measurement: measurement, originalFileName: originalFileName, filenameRules: filenameRules, context: context
        )
        if let requestedProfileID {
            guard let profile = book.profiles.first(where: { $0.id == requestedProfileID }) else {
                throw StandardizationRejected(code: "mapping_missing", detail: "profile '\(requestedProfileID)' is not in the Mapping Book")
            }
            guard applies(profile) else {
                throw StandardizationRejected(code: "mapping_incompatible", detail: "profile '\(requestedProfileID)' does not apply to this file and its confirmed context")
            }
            return profile
        }
        // A profile that is only for explicit use is never picked by the automatic choice.
        let candidates = book.profiles.filter { $0.explicitOnly != true && applies($0) }
        guard let first = candidates.first else {
            let detail = context.workflowID == nil ? "the workflow of this file is not confirmed" : "no profile applies to this file"
            throw StandardizationRejected(code: "mapping_missing", detail: detail)
        }
        guard candidates.count == 1 else {
            throw StandardizationRejected(
                code: "mapping_conflict", detail: "several profiles apply: \(candidates.map(\.id).sorted().joined(separator: ", "))"
            )
        }
        return first
    }

    /// The one applicability test, shared by automatic selection and the candidates offered to the user.
    static func applicability(
        book: MeasurementMappingBook, measurement: LoadedMeasurement, originalFileName: String,
        filenameRules: FilenameRuleSet?, context: MeasurementMappingContext
    ) throws -> (MeasurementMappingProfile) -> Bool {
        // Filename conditions are only evaluated with the Rules Book tokenizer, never a built-in guess.
        if filenameRules == nil, book.profiles.contains(where: {
            !($0.applicability.requiredFilenameTokens ?? []).isEmpty || !($0.applicability.excludedFilenameTokens ?? []).isEmpty
        }) {
            throw StandardizationRejected(code: "filename_rules_unavailable", detail: "the Rules Book filename rules are not available")
        }
        let tokens = Set(SampleTokenization.split(
            (originalFileName as NSString).deletingPathExtension, separators: filenameRules?.tokenization.separators ?? ""
        ).map { $0.lowercased() })
        return { profile in
            let rules = profile.applicability
            guard rules.containerFormat == measurement.format.rawValue,
                  WorkflowKey.isSame(rules.requiredWorkflowID, context.workflowID) else { return false }
            if let name = rules.firstColumnHeaderName, measurement.rawMetadata?.firstColumnHeaderName != name { return false }
            if let count = rules.expectedDataColumnCount,
               (measurement.rawMetadata?.detectedDataColumnCount ?? measurement.signals.count) != count { return false }
            let names = Set(measurement.signals.compactMap(\.rawLabel) + (measurement.rawMetadata?.declaredColumnNames ?? []))
            if !(rules.requiredRawLabels ?? []).allSatisfy(names.contains) { return false }
            if !(rules.requiredFilenameTokens ?? []).allSatisfy({ tokens.contains($0.lowercased()) }) { return false }
            if (rules.excludedFilenameTokens ?? []).contains(where: { tokens.contains($0.lowercased()) }) { return false }
            if let hash = rules.headerSignatureHash, hash.lowercased() != headerSignature(measurement) { return false }
            return true
        }
    }

    static func headerSignature(_ measurement: LoadedMeasurement) -> String {
        let declared = measurement.rawMetadata?.declaredColumnNames ?? []
        let names = declared.isEmpty ? measurement.signals.map { $0.rawLabel ?? "" } : declared
        return AssetHashing.sha256Hex(Data(names.joined(separator: "\n").utf8))
    }
}

enum MeasurementStandardizer {
    private struct Assigned {
        let column: Int
        let semantics: MeasurementColumnSemantics
        let sourceUnit: PhysicalQuantityUnitTag
        let required: Bool
        let requireComplete: Bool
    }

    static func standardize(
        measurement: LoadedMeasurement, profile: MeasurementMappingProfile, context: MeasurementMappingContext,
        appliedAt: String, checkCompleteness: Bool = true
    ) throws -> StandardizedTableDataset {
        try MeasurementMappingSelector.preflight(measurement)
        for key in profile.requiredContext ?? [] where context.conditions[key] == nil {
            throw StandardizationRejected(code: "missing_required_context", detail: "condition '\(key)' is not confirmed")
        }
        let channels = try deviceChannels(profile: profile, context: context)
        let names = columnNames(measurement)
        var assigned: [Int: Assigned] = [:]
        var conversionNotes: [MeasurementDiagnostic] = []

        for mapping in profile.columnMappings {
            let expansions: [(channel: String?, slot: String, instrument: Int?)]
            if let template = mapping.match.instrumentTemplate {
                // One expansion per instrument number the file's own column names show for this template.
                expansions = instrumentNumbers(template: template, names: names).map { (nil, mapping.channelSlot, $0) }
                if expansions.isEmpty, mapping.required {
                    throw StandardizationRejected(code: "missing_required_signal", detail: "no column of the form '\(template)'")
                }
            } else if mapping.match.bridgeTemplate != nil {
                expansions = channels.map { ($0, $0, nil) }
            } else if profile.deviceScope == .channelScoped, mapping.channelSlot != measurementFileChannelID,
                      !channels.contains(mapping.channelSlot) {
                // A fixed channel the Sample has not confirmed is never consumable.
                if mapping.required {
                    throw StandardizationRejected(code: "channel_unconfirmed", detail: "channel \(mapping.channelSlot) is required but not confirmed")
                }
                continue
            } else {
                expansions = [(nil, mapping.channelSlot, nil)]
            }
            for expansion in expansions {
                let found = columns(
                    matching: mapping.match, channelID: expansion.channel, instrument: expansion.instrument,
                    measurement: measurement, names: names, ignoreFrom: profile.ignoreColumnsFromIndex
                )
                guard let index = found.first else {
                    if mapping.required {
                        throw StandardizationRejected(code: "missing_required_signal", detail: "no column for '\(mapping.quantity.rawValue)' on \(expansion.slot)")
                    }
                    continue
                }
                guard found.count == 1 else {
                    throw StandardizationRejected(code: "ambiguous_column", detail: "several columns match '\(mapping.quantity.rawValue)' on \(expansion.slot)")
                }
                guard assigned[index] == nil else {
                    throw StandardizationRejected(code: "column_conflict", detail: "column \(index) is claimed by two mappings")
                }
                guard let unit = PhysicalQuantityUnitTag.typedUnit(mapping.sourceUnit) else {
                    throw StandardizationRejected(code: "mapping_invalid", detail: "unknown unit '\(mapping.sourceUnit)'")
                }
                let declared = measurement.signals[index].sourceUnit
                guard MeasurementUnitCatalog.isCompatible(declared: declared, mapped: unit) else {
                    throw StandardizationRejected(code: "unit_mismatch", detail: "column \(index) declares a unit that is not '\(mapping.sourceUnit)'")
                }
                var semantics = MeasurementMappingValidator.semantics(of: mapping, channelSlot: expansion.slot)
                if let harmonicTemplate = mapping.harmonicFromColumn, let instrument = expansion.instrument {
                    let resolved = harmonic(
                        template: harmonicTemplate, instrument: instrument, measurement: measurement, names: names
                    )
                    semantics.harmonic = resolved.0
                    if let note = resolved.1 { conversionNotes.append(note) }
                    if let violation = semantics.violation {
                        throw StandardizationRejected(code: "mapping_invalid", detail: violation)
                    }
                }
                assigned[index] = Assigned(
                    column: index, semantics: semantics,
                    sourceUnit: unit, required: mapping.required, requireComplete: mapping.missingValuePolicy == "requireComplete"
                )
            }
        }

        try rejectUndeclared(profile: profile, channels: channels, names: names, assigned: Set(assigned.keys), measurement: measurement)

        // Every required signal exists, and every column it rests on has data.
        var requiredColumns: [String: Set<Int>] = [:]
        for requirement in profile.requiredSignals {
            // A derived column is made below, or the whole file is refused there.
            if (profile.derivedColumns ?? []).contains(where: {
                MeasurementMappingValidator.matches(
                    $0.resolvedSemantics(conditionAmplitudeBasis: profile.conditionAmplitudeBasis),
                    quantity: requirement.quantity, role: requirement.role,
                    harmonic: requirement.harmonic, component: requirement.component
                )
            }) { continue }
            let slots = requirement.scope == "file" ? [measurementFileChannelID] : channels
            for slot in slots {
                let found = assigned.values.filter {
                    $0.semantics.channelSlot == slot && MeasurementMappingValidator.matches(
                        $0.semantics, quantity: requirement.quantity, role: requirement.role,
                        harmonic: requirement.harmonic, component: requirement.component
                    )
                }
                guard !found.isEmpty else {
                    throw StandardizationRejected(code: "missing_required_signal", detail: "'\(requirement.quantity.rawValue)' is missing on \(slot)")
                }
                requiredColumns[slot, default: []].formUnion(found.map(\.column))
            }
        }
        for item in assigned.values where item.required {
            requiredColumns[item.semantics.channelSlot, default: []].insert(item.column)
        }
        var missingNotes: [MeasurementDiagnostic] = []
        for item in assigned.values.sorted(by: { $0.column < $1.column }) {
            guard item.requireComplete || requiredColumns[item.semantics.channelSlot]?.contains(item.column) == true else { continue }
            let values = measurement.signals[item.column].values
            let missing = values.filter { !$0.isFinite }.count
            let label = "'\(item.semantics.quantity.rawValue)' on \(item.semantics.channelSlot)"
            if missing == values.count {
                throw StandardizationRejected(code: "missing_required_signal", detail: "\(label) has no valid value")
            }
            if missing > 0 {
                if item.requireComplete {
                    throw StandardizationRejected(code: "missing_required_signal", detail: "\(label) is missing \(missing) row(s) and must be complete")
                }
                missingNotes.append(MeasurementDiagnostic(
                    code: "mapping.missingValuesKept", message: "\(label): \(missing) row(s) without a value are kept in place.",
                    columnKey: measurement.signals[item.column].stableSourceKey, rowIndex: nil
                ))
            }
        }
        // Common axes and each channel's signals must overlap in at least one row.
        let common = requiredColumns[measurementFileChannelID] ?? []
        for slot in (channels.isEmpty ? [measurementFileChannelID] : channels) {
            let together = common.union(requiredColumns[slot] ?? [])
            guard (0..<measurement.rowCount).contains(where: { row in
                together.allSatisfy { measurement.signals[$0].values[row].isFinite }
            }) else {
                throw StandardizationRejected(code: "missing_required_signal", detail: "no row has all required signals of \(slot) together")
            }
        }

        var columns: [SemanticDatasetColumn] = try measurement.signals.enumerated().map { index, column in
            guard let item = assigned[index] else {
                return SemanticDatasetColumn(
                    stableSourceKey: column.stableSourceKey, sourceColumnIndex: column.sourceColumnIndex, rawLabel: column.rawLabel,
                    instrumentChannelLabel: column.instrumentChannelLabel, values: column.values,
                    valueUnit: column.sourceUnit, sourceUnit: column.sourceUnit, semantics: nil
                )
            }
            guard let values = MeasurementUnitCatalog.canonicalValues(column.values, from: item.sourceUnit),
                  let canonical = MeasurementUnitCatalog.canonical(for: item.semantics.unitFamily) else {
                throw StandardizationRejected(code: "mapping_invalid", detail: "column \(index) cannot be converted")
            }
            return SemanticDatasetColumn(
                stableSourceKey: column.stableSourceKey, sourceColumnIndex: column.sourceColumnIndex, rawLabel: column.rawLabel,
                instrumentChannelLabel: column.instrumentChannelLabel, values: values,
                valueUnit: canonical, sourceUnit: item.sourceUnit, semantics: item.semantics
            )
        }
        for (index, derived) in (profile.derivedColumns ?? []).enumerated() {
            let built = try excitationCurrent(derived, columns: columns, number: index, context: context, profile: profile, rowCount: measurement.rowCount)
            columns.append(built.0)
            conversionNotes.append(contentsOf: built.1)
        }
        conversionNotes.append(contentsOf: checkConsistency(profile: profile, channels: channels, columns: columns))

        let digest = try context.digest()
        let dataset = StandardizedTableDataset(
            loaderFormat: measurement.format, rowCount: measurement.rowCount, columns: columns,
            diagnostics: measurement.diagnostics + missingNotes + conversionNotes, rawMetadata: measurement.rawMetadata,
            mappingProvenance: MappingProvenanceSnapshot(
                profileID: profile.id, profileVersion: profile.version, profileContentHash: try profile.contentHash(),
                profileSnapshotJSON: try profile.canonicalJSON(), contextDigest: digest, appliedAt: appliedAt
            ),
            effectiveContext: EffectiveContextSnapshot(
                workflowID: context.workflowID, conditions: context.conditions,
                effectiveChannels: context.effectiveChannels, deviceScope: profile.deviceScope
            )
        )
        if checkCompleteness, case let .incomplete(reason) = MeasurementCompleteness.checkMappedSlice(dataset, source: measurement) {
            throw StandardizationRejected(code: "incomplete_scan", detail: reason)
        }
        return dataset
    }

    /// Printed-value rounding allowed between a row's voltage and current × resistance. Lock-in files
    /// write 10 decimals, so a few-nanovolt signal keeps only two or three digits.
    static let derivedVoltageRounding = 2e-10
    static let derivedRelativeTolerance = 1e-4
    /// Rows averaged for the current (as the version 1 reader does).
    static let derivedAveragingRows = 20

    /// Excitation current as one constant column: `V / R` from inliers (outlier rows are noted, not fatal),
    /// or from the confirmed `current` condition when the profile uses `currentFromContextCondition`.
    private static func excitationCurrent(
        _ derived: MeasurementMappingProfile.DerivedColumn, columns: [SemanticDatasetColumn], number: Int,
        context: MeasurementMappingContext, profile: MeasurementMappingProfile, rowCount: Int
    ) throws -> (SemanticDatasetColumn, [MeasurementDiagnostic]) {
        let semantics = derived.resolvedSemantics(conditionAmplitudeBasis: profile.conditionAmplitudeBasis)
        if derived.kind == MeasurementMappingProfile.currentFromContextKind {
            guard let raw = context.conditions[BuiltInConditionID.current]?.value,
                  let milliampere = MeasurementCompleteness.parseCurrentMilliampere(raw) else {
                throw StandardizationRejected(code: "missing_required_context", detail: "confirmed current condition cannot be parsed")
            }
            let column = SemanticDatasetColumn(
                stableSourceKey: "derived\(number)", sourceColumnIndex: columns.count, rawLabel: "Excitation current (confirmed condition)",
                instrumentChannelLabel: nil, values: Array(repeating: milliampere, count: rowCount),
                valueUnit: .current(.milliampere), sourceUnit: .current(.milliampere), semantics: semantics
            )
            return (column, [])
        }
        guard let voltageRef = derived.voltage, let resistanceRef = derived.resistance else {
            throw StandardizationRejected(code: "mapping_invalid", detail: "derived current needs voltage and resistance references")
        }
        func values(_ reference: MeasurementMappingProfile.SignalReference) throws -> [Double] {
            let matched = columns.filter { column in
                column.semantics.map {
                    MeasurementMappingValidator.matches(
                        $0, quantity: reference.quantity, role: reference.role, harmonic: reference.harmonic, component: reference.component
                    )
                } ?? false
            }
            guard matched.count == 1 else {
                throw StandardizationRejected(code: "missing_required_signal", detail: "the excitation current needs one '\(reference.quantity.rawValue)' column")
            }
            return matched[0].values
        }
        let voltage = try values(voltageRef)
        let resistance = try values(resistanceRef)
        let rows = voltage.indices.filter { voltage[$0].isFinite && resistance[$0].isFinite && resistance[$0] != 0 }
        guard !rows.isEmpty else {
            throw StandardizationRejected(code: "missing_required_signal", detail: "the excitation current cannot be computed: no row has a voltage and a non-zero resistance")
        }
        let ratios = rows.map { voltage[$0] / resistance[$0] }
        let typical = ratios.sorted()[ratios.count / 2]
        guard typical > 0 else {
            throw StandardizationRejected(code: "missing_required_signal", detail: "the excitation current is not positive")
        }
        var inliers: [Double] = []
        var offCount = 0
        for row in rows {
            if abs(voltage[row] - typical * resistance[row]) > derivedVoltageRounding + derivedRelativeTolerance * abs(voltage[row]) {
                offCount += 1
            } else {
                inliers.append(voltage[row] / resistance[row])
            }
        }
        let sample = inliers.isEmpty ? ratios : inliers
        let averaged = sample.prefix(derivedAveragingRows)
        let milliampere = CurrentUnitConverter.convert(averaged.reduce(0, +) / Double(averaged.count), from: .ampere, to: .milliampere)
        var notes: [MeasurementDiagnostic] = []
        if offCount > 0 {
            notes.append(MeasurementDiagnostic(
                code: "derived.currentOutlierRows",
                message: "voltage / resistance disagreed with the median current in \(offCount) of \(rows.count) row(s); used median inliers.",
                columnKey: "derived\(number)", rowIndex: nil
            ))
        }
        let column = SemanticDatasetColumn(
            stableSourceKey: "derived\(number)", sourceColumnIndex: columns.count, rawLabel: "Excitation current (V / R)",
            instrumentChannelLabel: nil, values: Array(repeating: milliampere, count: voltage.count),
            valueUnit: .current(.milliampere), sourceUnit: .current(.milliampere), semantics: semantics
        )
        return (column, notes)
    }

    /// The channel slots signals are bound to.
    private static func deviceChannels(profile: MeasurementMappingProfile, context: MeasurementMappingContext) throws -> [String] {
        let confirmed = context.effectiveChannels?.map(\.id) ?? []
        switch profile.deviceScope {
        case .singleDevice:
            guard confirmed.isEmpty || confirmed == [measurementFileChannelID] else {
                throw StandardizationRejected(code: "channel_conflict", detail: "a single-device file cannot have confirmed channels \(confirmed.joined(separator: ", "))")
            }
            return [measurementFileChannelID]
        case .channelScoped:
            guard !confirmed.isEmpty else {
                throw StandardizationRejected(code: "channel_unconfirmed", detail: "the channels of this Sample are not confirmed")
            }
            guard confirmed.allSatisfy({ MeasurementColumnSemantics.bridgeNumber(channelID: $0) != nil }) else {
                throw StandardizationRejected(code: "channel_conflict", detail: "confirmed channels \(confirmed.joined(separator: ", ")) are not bridge channels")
            }
            return confirmed
        }
    }

    /// A column's name: its own label, or the header's declared name at the same position.
    private static func columnNames(_ measurement: LoadedMeasurement) -> [String?] {
        let declared = measurement.rawMetadata?.declaredColumnNames ?? []
        return measurement.signals.map { column in
            column.rawLabel ?? (declared.indices.contains(column.sourceColumnIndex) ? declared[column.sourceColumnIndex] : nil)
        }
    }

    /// The instrument numbers a `{N}` template finds in the file's column names, in ascending order.
    private static func instrumentNumbers(template: String, names: [String?]) -> [Int] {
        Array(Set(names.compactMap { $0.flatMap { templateNumber($0, template: template) } })).sorted()
    }

    /// The harmonic one instrument reports in this Dataset; missing or varying values mark it `.unknown` with a diagnostic (#936).
    private static func harmonic(
        template: String, instrument: Int, measurement: LoadedMeasurement, names: [String?]
    ) -> (HarmonicSpec, MeasurementDiagnostic?) {
        let name = template.replacingOccurrences(of: MeasurementMappingProfile.channelPlaceholder, with: String(instrument))
        let matched = measurement.signals.indices.filter { names[$0] == name }
        guard matched.count == 1 else {
            return (.unknown, MeasurementDiagnostic(
                code: "mapping.harmonicNotConstant",
                message: "instrument \(instrument) has no single harmonic column '\(name)'; harmonic kept as unknown.",
                columnKey: nil, rowIndex: nil
            ))
        }
        let values = measurement.signals[matched[0]].values
        guard let first = values.first, first.isFinite, first >= 1, first == first.rounded(), first < 1000,
              values.allSatisfy({ $0 == first }) else {
            return (.unknown, MeasurementDiagnostic(
                code: "mapping.harmonicNotConstant",
                message: "'\(name)' is not one positive whole number in every row; harmonic kept as unknown.",
                columnKey: measurement.signals[matched[0]].stableSourceKey, rowIndex: nil
            ))
        }
        return (.order(Int(first)), nil)
    }

    private static func columns(
        matching match: MeasurementMappingProfile.ColumnMatch, channelID: String?, instrument: Int? = nil,
        measurement: LoadedMeasurement, names: [String?], ignoreFrom: Int? = nil
    ) -> [Int] {
        measurement.signals.indices.filter { index in
            if let limit = ignoreFrom, index >= limit { return false }
            let column = measurement.signals[index]
            if let label = match.rawLabel { return column.rawLabel == label }
            if let key = match.stableSourceKey { return column.stableSourceKey == key }
            if let template = match.instrumentTemplate {
                guard let instrument else { return false }
                return names[index] == template.replacingOccurrences(of: MeasurementMappingProfile.channelPlaceholder, with: String(instrument))
            }
            if let template = match.bridgeTemplate {
                guard let channelID, let number = MeasurementColumnSemantics.bridgeNumber(channelID: channelID) else { return false }
                return names[index] == template.replacingOccurrences(of: MeasurementMappingProfile.channelPlaceholder, with: String(number))
            }
            guard column.sourceColumnIndex == match.sourceColumnIndex else { return false }
            return match.declaredColumnName == nil || names[index] == match.declaredColumnName
        }
    }

    private static func rejectUndeclared(
        profile: MeasurementMappingProfile, channels: [String], names: [String?], assigned: Set<Int>,
        measurement: LoadedMeasurement
    ) throws {
        let allowed = profile.undeclaredColumnPolicy == "allowDeclaredAuxiliary"
        let confirmed = Set(channels.compactMap { MeasurementColumnSemantics.bridgeNumber(channelID: $0) })
        func isDeclaredAuxiliary(_ name: String) -> Bool {
            if profile.knownAuxiliaryRawLabels?.contains(name) == true { return true }
            return (profile.knownAuxiliaryTemplates ?? []).contains { template in
                if template == MeasurementMappingProfile.unconfirmedBridgeResistance {
                    guard let bridge = profile.channelBinding?.bridgeColumnTemplate,
                          let number = templateNumber(name, template: bridge) else { return false }
                    return !confirmed.contains(number)
                }
                return matches(name, template: template)
            }
        }
        let unknown = measurement.signals.indices.filter { index in
            if let limit = profile.ignoreColumnsFromIndex, index >= limit { return false }
            return !assigned.contains(index) && !(allowed && (names[index].map(isDeclaredAuxiliary) ?? false))
        }
        guard unknown.isEmpty else {
            let list = unknown.prefix(5).map { names[$0] ?? "column \($0)" }.joined(separator: ", ")
            throw StandardizationRejected(code: "undeclared_columns", detail: "\(unknown.count) column(s) are neither mapped nor declared auxiliary: \(list)")
        }
    }

    private static func pattern(_ template: String) -> String {
        "^" + NSRegularExpression.escapedPattern(for: template)
            .replacingOccurrences(of: NSRegularExpression.escapedPattern(for: MeasurementMappingProfile.channelPlaceholder), with: "([0-9]+)")
            .replacingOccurrences(of: "\\*", with: ".*") + "$"
    }

    private static func matches(_ name: String, template: String) -> Bool {
        name.range(of: pattern(template), options: .regularExpression) != nil
    }

    private static func templateNumber(_ name: String, template: String) -> Int? {
        guard let expression = try? NSRegularExpression(pattern: pattern(template)),
              let match = expression.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: name) else { return nil }
        return Int(name[range])
    }

    private static func checkConsistency(
        profile: MeasurementMappingProfile, channels: [String], columns: [SemanticDatasetColumn]
    ) -> [MeasurementDiagnostic] {
        var notes: [MeasurementDiagnostic] = []
        for check in profile.consistencyChecks ?? [] {
            for slot in channels {
                func values(_ reference: MeasurementMappingProfile.SignalReference) -> [Double]? {
                    let matched = columns.filter { column in
                        guard let semantics = column.semantics,
                              semantics.channelSlot == slot || semantics.channelSlot == measurementFileChannelID else { return false }
                        return MeasurementMappingValidator.matches(
                            semantics, quantity: reference.quantity, role: reference.role,
                            harmonic: reference.harmonic, component: reference.component
                        )
                    }
                    return matched.count == 1 ? matched[0].values : nil
                }
                guard let resistance = values(check.resistance),
                      let voltage = values(check.voltage),
                      let current = values(check.current)?.map({ CurrentUnitConverter.convert($0, from: .milliampere, to: .ampere) }) else {
                    notes.append(MeasurementDiagnostic(code: "mapping.consistencyNote", message: "consistency check skipped on \(slot): signal not unique", columnKey: nil, rowIndex: nil))
                    continue
                }
                var compared = 0
                var mismatched = 0
                for row in resistance.indices where resistance[row].isFinite && voltage[row].isFinite && current[row].isFinite && current[row] != 0 {
                    let expected = voltage[row] / current[row]
                    compared += 1
                    if abs(resistance[row] - expected) > check.relativeTolerance * max(abs(expected), abs(resistance[row])) {
                        mismatched += 1
                    }
                }
                if compared == 0 || mismatched > 0 {
                    notes.append(MeasurementDiagnostic(
                        code: "mapping.consistencyNote",
                        message: compared == 0 ? "no row on \(slot) could be checked" : "R differed from V/I beyond tolerance in \(mismatched) of \(compared) row(s) on \(slot)",
                        columnKey: nil, rowIndex: nil
                    ))
                }
            }
        }
        return notes
    }
}
