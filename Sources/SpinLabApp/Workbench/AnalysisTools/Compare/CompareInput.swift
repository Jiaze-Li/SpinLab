import Foundation

/// Input to the standalone compare tool: explicit groups of aligned observations across a controlled variable.
struct CompareInput: Codable, Equatable, Sendable {
    struct ValidationError: LocalizedError, Equatable {
        var errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    struct Entry: Codable, Equatable, Sendable {
        var sampleUID: String?
        var sample: String
        var device: String?
        var angleDeg: Double?
        var value: Double
        var error: Double?
        var source: String?
        var temperatureK: Double?
        var currentRmsA: Double?
        var frequencyHz: Double?

        init(
            sampleUID: String? = nil,
            sample: String,
            device: String? = nil,
            angleDeg: Double? = nil,
            value: Double,
            error: Double? = nil,
            source: String? = nil,
            temperatureK: Double? = nil,
            currentRmsA: Double? = nil,
            frequencyHz: Double? = nil
        ) {
            self.sampleUID = sampleUID
            self.sample = sample
            self.device = device
            self.angleDeg = angleDeg
            self.value = value
            self.error = error
            self.source = source
            self.temperatureK = temperatureK
            self.currentRmsA = currentRmsA
            self.frequencyHz = frequencyHz
        }
    }

    struct Group: Codable, Equatable, Sendable {
        var label: String
        var variableValue: Double?
        var entries: [Entry]

        init(label: String, variableValue: Double? = nil, entries: [Entry]) {
            self.label = label
            self.variableValue = variableValue
            self.entries = entries
        }
    }

    var variable: String
    var variableUnit: String?
    var quantity: String
    var quantityUnit: String
    var harmonic: Int?
    var method: String?
    var fixedConditions: [String: String]
    var groups: [Group]

    init(
        variable: String,
        variableUnit: String? = nil,
        quantity: String,
        quantityUnit: String,
        harmonic: Int? = nil,
        method: String? = nil,
        fixedConditions: [String: String] = [:],
        groups: [Group]
    ) {
        self.variable = variable
        self.variableUnit = variableUnit
        self.quantity = quantity
        self.quantityUnit = quantityUnit
        self.harmonic = harmonic
        self.method = method
        self.fixedConditions = fixedConditions
        self.groups = groups
    }

    /// Validates all values and returns a canonically ordered copy so equivalent inputs share one stable ID.
    func checked() throws -> CompareInput {
        let trimmedVariable = variable.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedVariable.isEmpty else {
            throw ValidationError("variable must not be empty")
        }
        let trimmedQuantity = quantity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuantity.isEmpty else {
            throw ValidationError("quantity must not be empty")
        }
        let trimmedQuantityUnit = quantityUnit.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !groups.isEmpty else {
            throw ValidationError("at least one comparison group is required")
        }

        var normalizedGroups: [Group] = []
        var seenLabels = Set<String>()
        for group in groups {
            let label = group.label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else {
                throw ValidationError("group label must not be empty")
            }
            guard seenLabels.insert(label).inserted else {
                throw ValidationError("duplicate group label: \(label)")
            }
            if let v = group.variableValue, !v.isFinite {
                throw ValidationError("group \(label) has a non-finite variableValue")
            }
            guard !group.entries.isEmpty else {
                throw ValidationError("group \(label) must contain at least one entry")
            }
            var seenSources = Set<String>()
            var normalizedEntries: [Entry] = []
            for entry in group.entries {
                let sampleName = entry.sample.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !sampleName.isEmpty else {
                    throw ValidationError("group \(label) has an entry with an empty sample name")
                }
                guard entry.value.isFinite else {
                    throw ValidationError("group \(label) sample \(sampleName) has a non-finite value")
                }
                if let error = entry.error, (!error.isFinite || error < 0) {
                    throw ValidationError("group \(label) sample \(sampleName) has an invalid error")
                }
                if let angle = entry.angleDeg, !angle.isFinite {
                    throw ValidationError("group \(label) sample \(sampleName) has a non-finite angleDeg")
                }
                if let temp = entry.temperatureK, !temp.isFinite {
                    throw ValidationError("group \(label) sample \(sampleName) has a non-finite temperatureK")
                }
                if let current = entry.currentRmsA, !current.isFinite {
                    throw ValidationError("group \(label) sample \(sampleName) has a non-finite currentRmsA")
                }
                if let freq = entry.frequencyHz, !freq.isFinite {
                    throw ValidationError("group \(label) sample \(sampleName) has a non-finite frequencyHz")
                }
                let source = entry.source?.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanedSource = (source?.isEmpty == true) ? nil : source
                if let cleanedSource, !seenSources.insert(cleanedSource).inserted {
                    throw ValidationError("group \(label) contains duplicate source \(cleanedSource)")
                }
                let device = entry.device?.trimmingCharacters(in: .whitespacesAndNewlines)
                let uid = entry.sampleUID?.trimmingCharacters(in: .whitespacesAndNewlines)
                normalizedEntries.append(Entry(
                    sampleUID: (uid?.isEmpty == true) ? nil : uid,
                    sample: sampleName,
                    device: (device?.isEmpty == true) ? nil : device,
                    angleDeg: entry.angleDeg,
                    value: entry.value,
                    error: entry.error,
                    source: cleanedSource,
                    temperatureK: entry.temperatureK,
                    currentRmsA: entry.currentRmsA,
                    frequencyHz: entry.frequencyHz
                ))
            }
            normalizedEntries.sort {
                ($0.sample, $0.device ?? "", $0.source ?? "", $0.value)
                    < ($1.sample, $1.device ?? "", $1.source ?? "", $1.value)
            }
            normalizedGroups.append(Group(
                label: label,
                variableValue: group.variableValue,
                entries: normalizedEntries
            ))
        }

        let allNumeric = normalizedGroups.allSatisfy { $0.variableValue != nil }
        if allNumeric {
            normalizedGroups.sort {
                let lv = $0.variableValue ?? 0
                let rv = $1.variableValue ?? 0
                if lv != rv { return lv < rv }
                return $0.label < $1.label
            }
        } else {
            normalizedGroups.sort { $0.label < $1.label }
        }

        let trimmedUnit = variableUnit?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMethod = method?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CompareInput(
            variable: trimmedVariable,
            variableUnit: (trimmedUnit?.isEmpty == true) ? nil : trimmedUnit,
            quantity: trimmedQuantity,
            quantityUnit: trimmedQuantityUnit,
            harmonic: harmonic,
            method: (trimmedMethod?.isEmpty == true) ? nil : trimmedMethod,
            fixedConditions: fixedConditions,
            groups: normalizedGroups
        )
    }
}
