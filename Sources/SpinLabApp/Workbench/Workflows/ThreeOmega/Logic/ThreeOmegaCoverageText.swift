import Foundation

// MARK: - Wording of the 3ω coverage facts
//
// Facts are stated plainly; a hint is worded as an option with its basis ("would allow ..."), never as a
// gap, a warning or a requirement. Nothing here counts a missing RT, angle or temperature as a problem.

struct ThreeOmegaCoverageText: Equatable, Sendable {
    struct Line: Equatable, Sendable, Identifiable {
        let title: String
        let text: String
        var id: String { title + text }
    }

    let facts: [Line]
    let hints: [String]

    init(_ facts: ThreeOmegaCoverageFacts) {
        var lines: [Line] = []
        if !facts.devices.isEmpty {
            lines.append(Line(title: "Measured", text: facts.devices.map { "\($0.label): \(Self.kelvinList($0.temperatures.map(\.kelvin)))" }.joined(separator: " · ")))
        }
        if !facts.sharedTemperatures.isEmpty {
            lines.append(Line(title: "Shared temperatures", text: facts.sharedTemperatures.map { "\(Self.kelvin($0.kelvin)) (\($0.devices.joined(separator: ", ")))" }.joined(separator: " · ")))
        }
        lines.append(Line(title: "Excitation", text: Self.excitationText(facts)))
        if !facts.repeats.isEmpty {
            lines.append(Line(title: "Repeated", text: facts.repeats.map { "\($0.device) at \(Self.kelvin($0.kelvin)) ×\($0.count)" }.joined(separator: " · ")))
        }
        if let last = facts.lastMeasuredAt {
            lines.append(Line(title: "Last measured", text: last.formatted(date: .abbreviated, time: .omitted)))
        }
        lines.append(Line(title: "For α/β", text: Self.needsText(facts)))
        if facts.unplacedCount > 0 {
            lines.append(Line(title: "Not placed", text: "\(facts.unplacedCount) file(s) record no device or no temperature, so they are not in the lists above"))
        }
        self.facts = lines
        self.hints = facts.hints.map(Self.hintText)
    }

    static func kelvin(_ value: Double) -> String {
        let text = value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
        return "\(text) K"
    }

    private static func kelvinList(_ values: [Double]) -> String {
        values.map(kelvin).joined(separator: ", ")
    }

    private static func currentText(_ value: Double) -> String {
        let text = abs(value) >= 100 ? String(format: "%.0f", value) : String(format: "%.3g", value)
        return "\(text) mA rms"
    }

    private static func excitationText(_ facts: ThreeOmegaCoverageFacts) -> String {
        let excitation = facts.excitation
        func part(_ name: String, _ groups: [ThreeOmegaCoverageFacts.ConditionGroup], unknown: [String], format: (Double) -> String) -> String {
            guard let first = groups.first else { return "\(name) unknown" }
            if groups.count == 1 && unknown.isEmpty && facts.unplacedCount == 0 {
                return "\(name) \(format(first.value)) on every device"
            }
            let label = groups.count > 1 ? "\(name) differs: " : "\(name) "
            let known = groups.map { "\(format($0.value)) (\($0.devices.joined(separator: ", ")))" }
            let tail = unknown.isEmpty ? "" : ", unknown (\(unknown.joined(separator: ", ")))"
            return label + known.joined(separator: "; ") + tail
        }
        var parts = [
            part("current", excitation.currentGroups, unknown: excitation.unknownCurrentDevices, format: currentText),
            part("frequency", excitation.frequencyGroups, unknown: excitation.unknownFrequencyDevices) {
                ThreeOmegaSampleComparison.frequencyText($0)
            },
        ]
        let count = excitation.notRecordedCount
        if count > 0 {
            parts.append("\(count) \(count == 1 ? "dataset" : "datasets") with unknown values")
        }
        return parts.joined(separator: " · ")
    }

    private static func needsText(_ facts: ThreeOmegaCoverageFacts) -> String {
        let rt: String
        if facts.resistance.datasetCount == 0 {
            rt = "RT: none in the Library"
        } else {
            let devices = facts.resistance.devices.isEmpty ? "" : " (\(facts.resistance.devices.joined(separator: ", ")))"
            rt = "RT: \(facts.resistance.datasetCount) file(s)\(devices)"
        }
        var geometry = "geometry: "
        if facts.geometry.incomplete.isEmpty && !facts.geometry.complete.isEmpty {
            geometry += "entered for every measured device"
        } else if facts.geometry.complete.isEmpty {
            geometry += "not entered yet"
        } else {
            geometry += "entered for \(facts.geometry.complete.joined(separator: ", ")), not for \(facts.geometry.incomplete.joined(separator: ", "))"
        }
        return "\(rt) · \(geometry)"
    }

    private static func hintText(_ hint: ThreeOmegaCoverageFacts.Hint) -> String {
        let temperatures = kelvinList(hint.temperaturesK)
        switch hint.kind {
        case .sameTemperatureAsOtherDevices:
            let others = hint.basis.joined(separator: ", ")
            return "\(hint.device) has no file at \(temperatures), where \(others) \(hint.basis.count == 1 ? "was" : "were") measured; measuring it there would allow a same-temperature comparison."
        case .sameDeviceInBatch:
            let other = hint.basis.joined(separator: ", ")
            return "\(hint.device) of \(other) was measured at \(temperatures); this Sample's \(hint.device) has no file there."
        }
    }
}
