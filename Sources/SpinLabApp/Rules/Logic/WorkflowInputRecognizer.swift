import Foundation
import SpinLabDomain

/// Recognizes workflow-declared inputs from filenames and folder names (#407):
/// 1. Instrument-labelled values (`T_… K`, `H_… Oe`, `Position_… degree`, `Iac_… A`, etc.)
///    are matched by label first and masked so they are never re-read as short tokens.
/// 2. Remaining tokens are split into `number + suffix` (or exact word) and resolved against
///    the workflow's declared inputs and `UnitBook`. Unknown suffixes and undeclared
///    quantities are ignored.
struct WorkflowInputRecognizer {
    struct LabelledValue: Equatable {
        let label: String
        let value: Double
        let unitText: String
    }

    struct Result: Equatable {
        var typedValues: [String: TypedConditionValue] = [:]
        var labelledValues: [LabelledValue] = []
    }

    func recognize(
        fileStem: String,
        folderTokensByLayer: [[String]],
        declaredInputs: [WorkflowDeclaredInput],
        separators: String
    ) -> Result {
        guard !declaredInputs.isEmpty else { return Result() }

        let declaredLabels = Set(
            declaredInputs
                .filter { $0.source == .instrumentLabel }
                .flatMap(\.matchers)
        )
        let (labelled, maskedStem) = extractAndMaskLabelledValues(from: fileStem, declaredLabels: declaredLabels)
        let fileTokens = compactSpacedUnitTokens(SampleTokenization.split(maskedStem, separators: separators))
        let folderTokenLayers = folderTokensByLayer.map { compactSpacedUnitTokens($0) }

        var typedValues: [String: TypedConditionValue] = [:]

        for input in declaredInputs where typedValues[input.id] == nil {
            switch input.source {
            case .fileContent:
                continue

            case .instrumentLabel:
                if let match = firstLabelledMatch(for: input.matchers, in: labelled),
                   let value = resolveQuantity(
                       value: match.value,
                       sourceUnitText: match.unitText,
                       targetUnitText: input.unit ?? input.sourceUnit ?? match.unitText,
                       declaredMatchers: []
                   ) {
                    typedValues[input.id] = value
                }

            case .filenameWord:
                if let token = firstMatchingToken(in: [fileTokens] + folderTokenLayers, where: { token in
                    input.matchers.contains { $0.caseInsensitiveCompare(token) == .orderedSame }
                }) {
                    let normalized = token.lowercased() == "wafer" ? "wafer" : token
                    typedValues[input.id] = .text(normalized)
                }

            case .filenameToken:
                if let resolved = firstMatchingTokenValue(
                    for: input,
                    in: [fileTokens] + folderTokenLayers
                ) {
                    typedValues[input.id] = resolved
                }
            }
        }

        return Result(typedValues: typedValues, labelledValues: labelled)
    }

    // MARK: - Instrument-labelled values

    private func extractAndMaskLabelledValues(
        from stem: String,
        declaredLabels: Set<String>
    ) -> ([LabelledValue], String) {
        // Match `<Label>_<number> <unit>` (with space) for any instrument label (e.g. Position_0.000000 degree),
        // or `<Label>_<number><unit>` (with or without space) for declared labels (e.g. T_50.004K, H_-0.029814 Oe).
        let spacedPattern = #"(?:^|[_\s])([A-Za-z][A-Za-z0-9]*)_([+-]?\d+(?:\.\d+)?)\s+([A-Za-z°℃Ωµμ]+)(?=$|[_\s])"#
        var patterns: [String] = [spacedPattern]
        if !declaredLabels.isEmpty {
            let escaped = declaredLabels
                .map { NSRegularExpression.escapedPattern(for: $0) }
                .sorted { $0.count > $1.count }
                .joined(separator: "|")
            patterns.append(#"(?:^|[_\s])("# + escaped + #")_([+-]?\d+(?:\.\d+)?)\s*([A-Za-z°℃Ωµμ]+)(?=$|[_\s])"#)
        }

        var collected: [(range: NSRange, value: LabelledValue)] = []
        let nsStem = stem as NSString
        let fullRange = NSRange(location: 0, length: nsStem.length)

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: stem, range: fullRange) {
                guard match.numberOfRanges == 4,
                      let labelRange = Range(match.range(at: 1), in: stem),
                      let numRange = Range(match.range(at: 2), in: stem),
                      let unitRange = Range(match.range(at: 3), in: stem),
                      let number = Double(stem[numRange]), number.isFinite else {
                    continue
                }
                let label = String(stem[labelRange])
                let unitText = String(stem[unitRange])
                // Exclude leading delimiter from masked range by starting at labelRange.
                let maskStart = nsStem.range(of: label, options: [], range: match.range).location
                let maskLength = NSMaxRange(match.range) - maskStart
                let maskRange = NSRange(location: maskStart, length: max(0, maskLength))
                if !collected.contains(where: { NSIntersectionRange($0.range, maskRange).length > 0 }) {
                    collected.append((maskRange, LabelledValue(label: label, value: number, unitText: unitText)))
                }
            }
        }

        collected.sort { $0.range.location < $1.range.location }
        var masked = stem as NSString
        for item in collected.reversed() {
            let spaces = String(repeating: " ", count: item.range.length)
            masked = masked.replacingCharacters(in: item.range, with: spaces) as NSString
        }
        return (collected.map(\.value), masked as String)
    }

    private func firstLabelledMatch(for matchers: [String], in labelled: [LabelledValue]) -> LabelledValue? {
        for matcher in matchers {
            if let exact = labelled.first(where: { $0.label == matcher }) {
                return exact
            }
            if let ci = labelled.first(where: { $0.label.caseInsensitiveCompare(matcher) == .orderedSame }) {
                return ci
            }
        }
        return nil
    }

    // MARK: - Short tokens (number + suffix)

    private func firstMatchingToken(
        in layers: [[String]],
        where predicate: (String) -> Bool
    ) -> String? {
        for tokens in layers {
            if let hit = tokens.first(where: predicate) {
                return hit
            }
        }
        return nil
    }

    private func firstMatchingTokenValue(
        for input: WorkflowDeclaredInput,
        in layers: [[String]]
    ) -> TypedConditionValue? {
        for tokens in layers {
            for token in tokens {
                guard let (number, suffix) = TypedConditionAccessor.splitNumberAndSuffix(token) else {
                    continue
                }
                switch input.valueKind {
                case .text:
                    if input.matchers.contains(where: { $0.caseInsensitiveCompare(suffix) == .orderedSame }) {
                        return .text(token)
                    }
                case .quantity:
                    let targetUnit = input.unit ?? suffix
                    if let resolved = resolveQuantity(
                        value: number,
                        sourceUnitText: suffix,
                        targetUnitText: targetUnit,
                        declaredMatchers: input.matchers
                    ) {
                        return resolved
                    }
                }
            }
        }
        return nil
    }

    private func resolveQuantity(
        value: Double,
        sourceUnitText: String,
        targetUnitText: String,
        declaredMatchers: [String]
    ) -> TypedConditionValue? {
        if declaredMatchers.contains(where: { $0.caseInsensitiveCompare(sourceUnitText) == .orderedSame }) {
            return .quantity(value, unit: targetUnitText)
        }
        guard let sourceUnit = UnitBook.parseAfterNumber(sourceUnitText),
              let targetUnit = UnitBook.parseAfterNumber(targetUnitText),
              let converted = UnitBook.convert(value, from: sourceUnit, to: targetUnit) else {
            return nil
        }
        return .quantity(converted, unit: targetUnitText)
    }

    private func compactSpacedUnitTokens(_ tokens: [String]) -> [String] {
        var result = tokens
        guard tokens.count > 1 else { return result }
        for idx in tokens.indices.dropLast() {
            let num = tokens[idx]
            let unit = tokens[tokens.index(after: idx)]
            if num.range(of: #"^[+-]?\d+(?:\.\d+)?$"#, options: .regularExpression) != nil,
               unit.range(of: #"^[A-Za-z°℃Ωµμ]+$"#, options: .regularExpression) != nil {
                result.append(num + unit)
            }
        }
        return result
    }
}
