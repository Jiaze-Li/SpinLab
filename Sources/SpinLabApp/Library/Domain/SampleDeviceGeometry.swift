import Foundation

// MARK: - Task 11 P5a — devices of a Sample and their dimensions (specs/03)
//
// A device is a structure patterned on the Sample, named by the angle of the current direction to the
// substrate axis and/or a number. It is not a separate entity: the table lives in the Sample's own
// `sample.json` (`deviceGeometry`), next to its default dimensions. A row's value overrides the default;
// the effective value is worked out by the analysis that reads it (Task 11 P5b) and never copied into the row.

/// One device's name: an angle in degrees, a number, or both. 180° and 0° are different devices.
struct SampleDeviceKey: Hashable, Codable, Sendable {
    var angleDeg: Double?
    var number: Int?

    init(angleDeg: Double? = nil, number: Int? = nil) {
        self.angleDeg = angleDeg
        self.number = number
    }

    var isValid: Bool { angleDeg != nil || number != nil }

    /// Stable text: `30deg`, `device2`, or `30deg#2` when both are known.
    var canonical: String {
        var parts: [String] = []
        if let angleDeg {
            parts.append((angleDeg == angleDeg.rounded() ? String(Int(angleDeg)) : String(angleDeg)) + "deg")
        }
        if let number { parts.append(angleDeg == nil ? "device\(number)" : "#\(number)") }
        return parts.joined()
    }
}

struct SampleDeviceGeometry: Codable, Equatable, Hashable, Sendable {
    struct Dimensions: Codable, Equatable, Hashable, Sendable {
        var lxxUm: Double?
        var lxyUm: Double?
        var thicknessNm: Double?

        var isEmpty: Bool { lxxUm == nil && lxyUm == nil && thicknessNm == nil }
    }

    struct Device: Codable, Equatable, Hashable, Sendable {
        var angleDeg: Double?
        var number: Int?
        var lxxUm: Double?
        var lxyUm: Double?
        var thicknessNm: Double?

        var key: SampleDeviceKey { SampleDeviceKey(angleDeg: angleDeg, number: number) }
    }

    var defaults: Dimensions = Dimensions()
    var devices: [Device] = []

    var isEmpty: Bool { defaults.isEmpty && devices.isEmpty }

    /// Every device needs an angle or a number, and no two share a name.
    var problem: String? {
        var seen: Set<SampleDeviceKey> = []
        for device in devices {
            guard device.key.isValid else { return "a device needs an angle or a number" }
            guard seen.insert(device.key).inserted else { return "device \(device.key.canonical) is listed twice" }
        }
        return nil
    }
}

// MARK: - Task 11 P5b — reading a device from a condition text, and the effective dimensions of a row

extension SampleDeviceKey {
    private static let numberPattern = try! NSRegularExpression(pattern: #"^device[\s_]*(\d+)$"#, options: .caseInsensitive)
    private static let anglePattern = try! NSRegularExpression(pattern: #"^([+-]?\d+(?:\.\d+)?)\s*(?:deg|°)?$"#, options: .caseInsensitive)

    /// `30deg`, `30`, `30.0`, `30°` → angle 30; `device2` → number 2 (angle unknown). Anything else
    /// (`wafer`, empty, free text) is not a device name and gives `nil`: it is never guessed.
    init?(conditionText: String) {
        let text = conditionText.trimmingCharacters(in: .whitespacesAndNewlines)
        let whole = NSRange(text.startIndex..., in: text)
        if let match = Self.numberPattern.firstMatch(in: text, range: whole),
           let range = Range(match.range(at: 1), in: text), let number = Int(text[range]) {
            self.init(number: number)
        } else if let match = Self.anglePattern.firstMatch(in: text, range: whole),
                  let range = Range(match.range(at: 1), in: text), let angle = Double(text[range]), angle.isFinite {
            self.init(angleDeg: angle)
        } else {
            return nil
        }
    }
}

/// Where one effective dimension came from.
enum DeviceDimensionOrigin: String, Codable, Equatable, Sendable {
    case deviceRow
    case sampleDefault
}

/// The dimensions an analysis uses for one device, each with its origin. `nil` = not entered anywhere.
struct EffectiveDeviceDimensions: Codable, Equatable, Hashable, Sendable {
    struct Value: Codable, Equatable, Hashable, Sendable {
        let value: Double
        let origin: DeviceDimensionOrigin
    }
    let device: String
    let lxxUm: Value?
    let lxyUm: Value?
    let thicknessNm: Value?

    var isComplete: Bool { lxxUm != nil && lxyUm != nil && thicknessNm != nil }
    var missingNames: [String] {
        [(lxxUm, "Lxx"), (lxyUm, "Lxy"), (thicknessNm, "d")].compactMap { $0.0 == nil ? $0.1 : nil }
    }
}

extension SampleDeviceGeometry {
    /// The row of this device. An exact name wins; a name with only an angle (or only a number) also
    /// finds the one row that agrees on it. Two candidates, or none, give `nil`: no device is guessed.
    func row(for key: SampleDeviceKey) -> Device? {
        if let exact = devices.first(where: { $0.key == key }) { return exact }
        let candidates: [Device]
        if key.number == nil, let angle = key.angleDeg {
            candidates = devices.filter { $0.angleDeg == angle }
        } else if key.angleDeg == nil, let number = key.number {
            candidates = devices.filter { $0.number == number }
        } else {
            candidates = []
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    /// Row value first, then the Sample default (inherited, never copied). `nil` = the device has no row.
    func effectiveDimensions(for key: SampleDeviceKey) -> EffectiveDeviceDimensions? {
        guard let device = row(for: key) else { return nil }
        func pick(_ own: Double?, _ fallback: Double?) -> EffectiveDeviceDimensions.Value? {
            if let own { return .init(value: own, origin: .deviceRow) }
            if let fallback { return .init(value: fallback, origin: .sampleDefault) }
            return nil
        }
        return EffectiveDeviceDimensions(
            device: device.key.canonical,
            lxxUm: pick(device.lxxUm, defaults.lxxUm),
            lxyUm: pick(device.lxyUm, defaults.lxyUm),
            thicknessNm: pick(device.thicknessNm, defaults.thicknessNm)
        )
    }
}

extension SampleDeviceGeometry {
    /// What an analysis declares it used for one device: the effective dimensions with where each came
    /// from. Equal text = the numbers an analysis made are still the ones the Sample gives.
    static func declaration(_ geometry: SampleDeviceGeometry?, device: String) -> String {
        guard let key = SampleDeviceKey(conditionText: device), let dims = geometry?.effectiveDimensions(for: key) else { return "none" }
        func text(_ v: EffectiveDeviceDimensions.Value?) -> String { v.map { "\($0.value)/\($0.origin.rawValue)" } ?? "-" }
        return "lxx=\(text(dims.lxxUm));lxy=\(text(dims.lxyUm));d=\(text(dims.thicknessNm))"
    }

    /// Key under which a Plot's manifest declares the geometry it used (`XYCurvesPlotCodec.ScienceParameters.declaredInputs`).
    static func declarationKey(sampleUID: String, device: String) -> String { "geometry:\(sampleUID):\(device)" }
}
