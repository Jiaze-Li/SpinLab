import Foundation

// MARK: - Task 11 P5b — what α/β may be derived from, for sweeps read from standard Datasets
//
// α/β needs the device's own dimensions (from the Sample's device table), an RT curve, a current that
// was checked, and the 3ω harmonic. Whatever is missing is named; no number is produced from a guess.

struct ThreeOmegaStandardScalingPlan: Equatable {
    /// The device whose sweeps are fitted; nil when the sweeps name no readable device.
    let device: String?
    /// Sweeps of that device only (each device has its own geometry and RT).
    let sweeps: [ThreeOmegaFieldSweepResult]
    /// Effective dimensions of that device, with where each came from.
    let dimensions: EffectiveDeviceDimensions?
    let geometry: ThreeOmegaGeometry
    /// Why α/β cannot be derived (empty = it can).
    let blockers: [String]
    /// The RT curve belongs to another device of the Sample than the sweeps (chosen by the user).
    let usesOtherDeviceRT: Bool

    var isReady: Bool { blockers.isEmpty }

    /// Devices present among the standard sweeps, in a stable order (unreadable device names last).
    static func devices(of sweeps: [ThreeOmegaFieldSweepResult]) -> [String?] {
        var seen: [String?] = []
        for sweep in sweeps {
            let device = sweep.standardInput?.device
            if !seen.contains(where: { $0 == device }) { seen.append(device) }
        }
        return seen.sorted { ($0 ?? "\u{10FFFF}") < ($1 ?? "\u{10FFFF}") }
    }

    /// - Parameters:
    ///   - requestedDevice: the device the user chose; the first device otherwise.
    ///   - geometryBySample: the device table of each Sample (nil = the Sample has none).
    static func make(
        sweeps: [ThreeOmegaFieldSweepResult], requestedDevice: String?, harmonic: Int,
        geometryBySample: [String: SampleDeviceGeometry?], geometryErrors: [String: String] = [:],
        rt: ThreeOmegaRTResult?, rtSampleUID: String? = nil
    ) -> ThreeOmegaStandardScalingPlan {
        let standard = sweeps.filter { $0.standardInput != nil }
        let available = devices(of: standard)
        let device: String? = {
            if let requestedDevice, available.contains(where: { $0 == requestedDevice }) { return requestedDevice }
            return available.first ?? nil
        }()
        let chosen = standard.filter { $0.standardInput?.device == device }
        var blockers: [String] = []

        if harmonic != 3 {
            blockers.append("α/β scaling is defined for the 3ω signal only; \(harmonic)ω is analysed without it")
        }
        for sweep in chosen {
            if let reason = sweep.standardInput?.scalingBlockedReason {
                blockers.append("T=\(Int(sweep.temperatureK.rounded())) K: \(reason)")
            }
        }
        let samples = Set(chosen.compactMap { $0.standardInput?.sampleUID })
        var dimensions: EffectiveDeviceDimensions?
        if samples.count > 1 {
            blockers.append("the sweeps belong to \(samples.count) Samples; choose the sweeps of one Sample")
        } else if let uid = samples.first {
            if let error = geometryErrors[uid] {
                blockers.append("the Sample's device table could not be read: \(error)")
            } else if let key = device.flatMap({ SampleDeviceKey(conditionText: $0) }) {
                let table = geometryBySample[uid] ?? nil
                if let table, let found = table.effectiveDimensions(for: key) {
                    dimensions = found
                    if !found.isComplete {
                        blockers.append("\(found.missingNames.joined(separator: ", ")) of device \(key.canonical) is not entered on the Sample; add it there")
                    }
                } else {
                    blockers.append("device \(key.canonical) has no row in the Sample's device table; add it on the Sample")
                }
            } else {
                blockers.append("the measurement names no device that can be matched to the Sample's device table")
            }
        }

        var otherDevice = false
        if let rt {
            if rt.temperatureK.isEmpty || rt.rxx.isEmpty || rt.temperatureK.count != rt.rxx.count {
                blockers.append("the chosen RT curve has no usable data")
            }
            if let rtSampleUID, let uid = samples.first, rtSampleUID != uid {
                blockers.append("the chosen RT curve belongs to another Sample; choose an RT of this Sample")
            }
            let rtKey = SampleDeviceKey(conditionText: rt.device)
            otherDevice = rtKey != nil && device.flatMap { SampleDeviceKey(conditionText: $0) } != rtKey
        } else {
            blockers.append("no RT curve is chosen")
        }

        var geometry = ThreeOmegaGeometry()
        if let dimensions {
            geometry.lxx = dimensions.lxxUm?.value ?? 0
            geometry.lxy = dimensions.lxyUm?.value ?? 0
            geometry.dNm = dimensions.thicknessNm?.value ?? 0
        }
        return ThreeOmegaStandardScalingPlan(
            device: device, sweeps: chosen, dimensions: dimensions, geometry: geometry,
            blockers: blockers, usesOtherDeviceRT: otherDevice
        )
    }
}
