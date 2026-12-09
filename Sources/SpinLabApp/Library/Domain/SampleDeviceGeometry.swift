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
