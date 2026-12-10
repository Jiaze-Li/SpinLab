import Foundation

// MARK: - Task 11 P5b — what α/β may be derived from, for sweeps read from standard Datasets
//
// α/β needs the device's own dimensions (from the Sample's device table), an RT curve, a current that
// was checked, and the 3ω harmonic. Whatever is missing is named; no number is produced from a guess.

struct ThreeOmegaStandardScalingPlan: Equatable {
    /// The one device of the run; nil when the sweeps name no readable device.
    let device: String?
    /// The run's standard sweeps, all of that device.
    let sweeps: [ThreeOmegaFieldSweepResult]
    /// Effective dimensions of that device, with where each came from.
    let dimensions: EffectiveDeviceDimensions?
    let geometry: ThreeOmegaGeometry
    /// Why α/β cannot be derived (empty = it can).
    let blockers: [String]

    var isReady: Bool { blockers.isEmpty }

    /// One analysis covers one device of one Sample: why these sweeps are not analysed, or nil when they may be.
    /// A sweep that names no readable device cannot be shown to be the same device as one that does.
    static func oneDeviceRefusal(_ sweeps: [ThreeOmegaFieldSweepResult]) -> String? {
        var names: [String: String] = [:]
        for sweep in sweeps {
            guard let input = sweep.standardInput else { continue }
            let sample = sweep.sampleID?.components(separatedBy: "#").first ?? ""
            names[input.sampleUID + "\u{1F}" + (input.device ?? "")] = "\(sample) \(input.device ?? "unknown device")"
        }
        guard names.count > 1 else { return nil }
        return "Not analyzed: the selection covers \(names.count) devices (\(names.values.sorted().joined(separator: ", "))). Select the files of one device only."
    }

    /// - Parameters:
    ///   - sweeps: sweeps of one device (see `oneDeviceRefusal`).
    ///   - geometryBySample: the device table of each Sample (nil = the Sample has none).
    static func make(
        sweeps: [ThreeOmegaFieldSweepResult], harmonic: Int,
        geometryBySample: [String: SampleDeviceGeometry?], geometryErrors: [String: String] = [:],
        rt: ThreeOmegaRTResult?, rtSampleUID: String? = nil
    ) -> ThreeOmegaStandardScalingPlan {
        let chosen = sweeps.filter { $0.standardInput != nil }
        let device = chosen.first?.standardInput?.device
        let sampleUID = chosen.first?.standardInput?.sampleUID
        var blockers: [String] = []

        if harmonic != 3 {
            blockers.append("α/β scaling is defined for the 3ω signal only; \(harmonic)ω is analysed without it")
        }
        for sweep in chosen {
            if let reason = sweep.standardInput?.scalingBlockedReason {
                blockers.append("T=\(Int(sweep.temperatureK.rounded())) K: \(reason)")
            }
        }
        var dimensions: EffectiveDeviceDimensions?
        if let uid = sampleUID {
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

        if let rt {
            if rt.temperatureK.isEmpty || rt.rxx.isEmpty || rt.temperatureK.count != rt.rxx.count {
                blockers.append("the chosen RT curve has no usable data")
            }
            if let rtSampleUID, let uid = sampleUID, rtSampleUID != uid {
                blockers.append("the chosen RT curve belongs to another Sample; choose an RT of this Sample")
            }
            let rtKey = SampleDeviceKey(conditionText: rt.device)
            if let rtKey, let key = device.flatMap({ SampleDeviceKey(conditionText: $0) }), key != rtKey {
                blockers.append("the chosen RT curve was recorded for device \(rtKey.canonical); choose an RT of device \(key.canonical)")
            }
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
            blockers: blockers
        )
    }
}
