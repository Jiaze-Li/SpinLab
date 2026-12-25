import Foundation
import SpinLabCore
import SpinLabDomain

/// Says where a label of a raw-value plot was read, in the words of `RawPlotRecord.Plot.origins`.
enum RawPlotLabelOrigin {
    /// The origins of the device and temperature the Library states for a measurement.
    static func labels(_ conditions: [String: ContextConditionValue], fileName: String) -> [String: String] {
        let facts = conditions.filter { $0.value.origin.isConfirmed }
        let name = fileName.lowercased()
        var origins: [String: String] = [:]
        func add(_ label: String, spelled: String?) {
            guard let stated = facts[label] else { return }
            let isInName = spelled.map { name.range(of: "(?<![0-9.])\(NSRegularExpression.escapedPattern(for: $0.lowercased()))(?![0-9a-z.])", options: .regularExpression) != nil } ?? false
            origins[label] = of(stated.origin) == "rule" && isInName ? "fileName" : of(stated.origin)
        }
        let values = facts.mapValues(\.value)
        add("device", spelled: TypedConditionAccessor.deviceName(conditions: values).map { SampleDeviceKey(conditionText: $0)?.canonical ?? $0 })
        add("temperature", spelled: TypedConditionAccessor.temperatureK(conditions: values).map { "\(RawPlotFigures.number($0))k" })
        return origins
    }

    static func of(_ origin: ContextOrigin) -> String {
        switch origin {
        case .rule: return "rule"
        case .manual: return "person"
        case .fallback, .unknown: return "guess"
        }
    }
}
