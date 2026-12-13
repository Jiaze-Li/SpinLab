import Foundation
import SpinLabDomain

/// Pure grouping of workflow search hits into the unified Workbench data pane tree:
/// `batch → sample → device`, with an "All devices" summary row when a sample has
/// named or multiple devices.
enum WorkbenchDataPaneTree {

    struct DeviceNode: Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let isUnspecified: Bool
        let hits: [WorkflowMeasurementSearchHit]
    }

    struct SampleNode: Identifiable, Hashable, Sendable {
        let id: String
        let sampleKey: String
        let displayTitle: String
        let allHits: [WorkflowMeasurementSearchHit]
        let devices: [DeviceNode]

        /// Shows an "All devices" row when the sample has multiple devices or at least one named device.
        var showsAllDevicesRow: Bool {
            devices.count > 1 || devices.contains(where: { !$0.isUnspecified })
        }

        /// Flattens directly to hit rows only when there is a single unspecified device group.
        var flattensDeviceLevel: Bool {
            devices.count == 1 && devices[0].isUnspecified
        }
    }

    struct BatchNode: Identifiable, Hashable, Sendable {
        let id: String
        let batchLabel: String
        let isUnbatched: Bool
        let samples: [SampleNode]

        var totalHitCount: Int {
            samples.reduce(0) { $0 + $1.allHits.count }
        }
    }

    static let unbatchedLabel = "No Batch"
    static let unknownSampleLabel = "Unknown Sample"
    static let unspecifiedDeviceLabel = "Unspecified"

    static func build(from hits: [WorkflowMeasurementSearchHit]) -> [BatchNode] {
        guard !hits.isEmpty else { return [] }

        let byBatch = Dictionary(grouping: hits) { hit -> String in
            let trimmed = hit.batchID.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "" : trimmed
        }

        return byBatch.keys.sorted(by: compareBatchKeys).map { batchKey in
            let batchHits = byBatch[batchKey] ?? []
            let isUnbatched = batchKey.isEmpty
            let batchLabel = isUnbatched ? unbatchedLabel : batchKey
            let batchID = isUnbatched ? "__unbatched__" : batchKey

            let bySample = Dictionary(grouping: batchHits) { hit -> String in
                hit.sampleKey.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            let samples = bySample.keys.sorted(by: compareSampleKeys).map { sampleKey -> SampleNode in
                let sampleHits = bySample[sampleKey] ?? []
                let displayTitle = resolveSampleDisplayTitle(sampleKey: sampleKey, hits: sampleHits)
                let sampleNodeID = "\(batchID)::\(sampleKey.isEmpty ? "__unknown_sample__" : sampleKey)"

                let byDevice = Dictionary(grouping: sampleHits) { hit -> String in
                    let trimmed = (hit.deviceName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? "" : trimmed
                }

                let devices = byDevice.keys.sorted(by: compareDeviceKeys).map { deviceKey -> DeviceNode in
                    let isUnspecified = deviceKey.isEmpty
                    let name = isUnspecified ? unspecifiedDeviceLabel : deviceKey
                    return DeviceNode(
                        id: "\(sampleNodeID)::\(isUnspecified ? "__unspecified__" : deviceKey)",
                        name: name,
                        isUnspecified: isUnspecified,
                        hits: byDevice[deviceKey] ?? []
                    )
                }

                return SampleNode(
                    id: sampleNodeID,
                    sampleKey: sampleKey,
                    displayTitle: displayTitle,
                    allHits: sampleHits,
                    devices: devices
                )
            }

            return BatchNode(
                id: batchID,
                batchLabel: batchLabel,
                isUnbatched: isUnbatched,
                samples: samples
            )
        }
    }

    private static func resolveSampleDisplayTitle(
        sampleKey: String,
        hits: [WorkflowMeasurementSearchHit]
    ) -> String {
        for hit in hits {
            let candidate = hit.sampleBatchAndSubstrate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty { return candidate }
        }
        return sampleKey.isEmpty ? unknownSampleLabel : sampleKey
    }

    private static func compareBatchKeys(_ lhs: String, _ rhs: String) -> Bool {
        if lhs.isEmpty != rhs.isEmpty { return rhs.isEmpty }
        return lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    private static func compareSampleKeys(_ lhs: String, _ rhs: String) -> Bool {
        if lhs.isEmpty != rhs.isEmpty { return rhs.isEmpty }
        return lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    private static func compareDeviceKeys(_ lhs: String, _ rhs: String) -> Bool {
        if lhs.isEmpty != rhs.isEmpty { return rhs.isEmpty }
        return lhs.localizedStandardCompare(rhs) == .orderedAscending
    }
}
