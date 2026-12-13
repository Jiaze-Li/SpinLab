import Foundation

// MARK: - Task 11 P5b — what α/β may be derived from, for sweeps read from standard Datasets
//
// α/β needs one device, that device's own dimensions (from the Sample's device table) and an RT curve.
// Whatever is missing is named; no number is produced from a guess. A scientific doubt (an RT of another
// device or another Sample, a harmonic other than 3ω, loops) never refuses and never waits: α/β is computed,
// the doubt is shown, and it is recorded with any value the user then writes (specs/01, K9).

struct ThreeOmegaStandardScalingPlan: Equatable {
    /// The one device of the run; nil when the sweeps name no readable device or name several.
    let device: String?
    /// Every device the run's sweeps name ("Sample device"), sorted; more than one means no α/β.
    let devices: [String]
    /// The run's standard sweeps.
    let sweeps: [ThreeOmegaFieldSweepResult]
    /// Effective dimensions of that device, with where each came from.
    let dimensions: EffectiveDeviceDimensions?
    let geometry: ThreeOmegaGeometry
    /// What is missing, so α/β cannot be computed at all (mathematically, not as a scientific judgement).
    let blockers: [String]
    /// Scientific doubts about the inputs: shown, never blocking, and recorded with a written value.
    let concerns: [String]

    var isReady: Bool { blockers.isEmpty }

    /// The devices the sweeps name, as "Sample device". A sweep that names no readable device cannot be
    /// shown to be the same device as one that does, so it counts as a device of its own.
    static func deviceNames(_ sweeps: [ThreeOmegaFieldSweepResult]) -> [String] {
        var names: [String: String] = [:]
        for sweep in sweeps {
            guard let input = sweep.standardInput else { continue }
            let sample = sweep.sampleID?.components(separatedBy: "#").first ?? ""
            names[input.sampleUID + "\u{1F}" + (input.device ?? "")] = "\(sample) \(input.device ?? "unknown device")"
        }
        return names.values.sorted()
    }

    /// - Parameters:
    ///   - sweeps: the run's sweeps; any number of devices (α/β is offered for exactly one).
    ///   - geometryBySample: the device table of each Sample (nil = the Sample has none).
    ///   - rtSampleUID: the Sample the chosen RT Dataset belongs to, when it is a standard Dataset.
    static func make(
        sweeps: [ThreeOmegaFieldSweepResult], harmonic: Int,
        geometryBySample: [String: SampleDeviceGeometry?], geometryErrors: [String: String] = [:],
        rt: ThreeOmegaRTResult?, rtSampleUID: String? = nil
    ) -> ThreeOmegaStandardScalingPlan {
        let chosen = sweeps.filter { $0.standardInput != nil }
        let devices = deviceNames(chosen)
        let several = devices.count > 1
        let device = several ? nil : chosen.first?.standardInput?.device
        let sampleUID = chosen.first?.standardInput?.sampleUID
        var blockers: [String] = []

        if several {
            // Each device has its own dimensions, so one fit over several devices has no meaning.
            blockers.append("α/β is fitted for one device at a time; the selection covers \(devices.count) devices (\(devices.joined(separator: ", "))). The other plots are shown; pick one device for α/β")
        }
        var concerns: [String] = []
        if harmonic != 3 {
            concerns.append("α/β scaling assumes the 3ω signal; this run uses \(harmonic)ω")
        }
        concerns += chosen.flatMap { sweep in
            (sweep.standardInput?.concerns ?? []).map { "T=\(Int(sweep.temperatureK.rounded())) K: \($0)" }
        }
        var dimensions: EffectiveDeviceDimensions?
        if !several, let uid = sampleUID {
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
                concerns.append("the RT curve is from another Sample")
            }
            let rtKey = SampleDeviceKey(conditionText: rt.device)
            if let rtKey, let key = device.flatMap({ SampleDeviceKey(conditionText: $0) }), key != rtKey {
                concerns.append("RT is from device \(rtKey.canonical), the sweeps are device \(key.canonical)")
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
            device: device, devices: devices, sweeps: chosen, dimensions: dimensions, geometry: geometry,
            blockers: blockers, concerns: concerns
        )
    }
}
