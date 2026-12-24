import Foundation

/// Applies a persisted XY rotation series order to the analysed sweeps.
struct AlignXYSeriesOrderUseCase {

    static func applySeriesOrder(_ order: [String]?, to sweeps: [XYRotationAngleSweep]) -> [XYRotationAngleSweep] {
        guard let order, !order.isEmpty else { return sweeps }
        let byID = Dictionary(uniqueKeysWithValues: sweeps.map { ($0.id, $0) })
        var result: [XYRotationAngleSweep] = []
        var consumed = Set<String>()
        for id in order {
            if let s = byID[id] {
                result.append(s)
                consumed.insert(id)
            }
        }
        for s in sweeps where !consumed.contains(s.id) {
            result.append(s)
        }
        return result
    }
}
