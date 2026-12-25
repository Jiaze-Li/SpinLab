import Foundation
import SpinLabDomain

/// A display supplement inside a sealed loop file: the same signals as the fit and the plots, which it does not change.
/// Every angle appears on the same axes. Each sweep is stored once.
struct ThreeOmegaHarmonicReport: Codable, Hashable, Sendable {
    typealias Figures = ThreeOmegaStandardFigureSet
    typealias Sweep = Figures.Sweep

    struct Trace: Codable, Hashable, Sendable {
        let device: String
        let datasetID: String
        let revision: Int
        let fieldT: [Double]
        let volts: [Double]
    }

    struct Pair: Codable, Hashable, Sendable {
        let devices: [String]
        var correlation: Double?
        var mismatch: Double?
        var passes: Bool?
        var deltaVolts: Double?
    }

    /// The limits of the 1ω check. `current` is their only home; a report records the ones it was made with.
    struct Screening: Codable, Hashable, Sendable {
        var minimumCorrelation: Double
        /// Largest RMS difference of the centred loops as a fraction of their mean peak-to-peak span.
        var maximumMismatch: Double

        static let current = Screening(minimumCorrelation: 0.99, maximumMismatch: 0.05)
    }

    var schema = "spinlab.harmonic-report/v1"
    let component: String
    let traces: [Trace]
    let pairs: [Pair]
    /// Set in a 1ω report; nil in one saved before it was recorded.
    var screening: Screening? = nil

    static func attach(to specs: inout [Figures.Spec], reads: [Figures.DatasetRead]) {
        let byID = Dictionary(grouping: reads, by: { $0.datasetID })
        for i in specs.indices {
            let f = specs[i].figure
            guard f.view == "processed", f.kind == "loopOverlay", (1...3).contains(f.harmonic),
                  let devices = f.devices, devices.count >= 2 else { continue }
            let sweeps = f.datasets.compactMap { ref -> Sweep? in
                guard let matches = byID[ref.id], matches.count == 1, let read = matches.first,
                      read.sampleUID == f.sampleUID, let sweep = read.outcome(f.harmonic).sweep,
                      sweep.revision == ref.revision, devices.contains(sweep.device) else { return nil }
                return sweep
            }
            guard sweeps.count == f.datasets.count else { continue }
            specs[i].data.harmonicReport = make(harmonic: f.harmonic, devices: devices, sweeps: sweeps)
        }
    }

    static func make(harmonic: Int, devices: [String], sweeps: [Sweep]) -> Self {
        let traces = sweeps.compactMap { sweep -> Trace? in
            guard sweep.harmonic == harmonic, let v = sweep.reportVolts, v.count == sweep.field.count,
                  v.count >= 4, v.allSatisfy(\.isFinite), sweep.field.allSatisfy(\.isFinite) else { return nil }
            // Shift both branches together by a single constant. Retain the slope and amplitude.
            let directions = Figures.branches(field: sweep.field)
            let offsets = [directions.up, directions.down].compactMap { runs -> Double? in
                guard let index = runs.joined().min(by: { abs(sweep.field[$0]) < abs(sweep.field[$1]) }) else { return nil }
                return v[index]
            }
            let offset = offsets.count == 2 ? Figures.mean(offsets) : 0
            let shifted = v.map { $0 - offset }
            guard shifted.allSatisfy(\.isFinite) else { return nil }
            return Trace(device: sweep.device, datasetID: sweep.datasetID, revision: sweep.revision,
                         fieldT: sweep.field, volts: shifted)
        }
        var pairs: [Pair] = []
        let ordered = devices.filter { $0 == "0deg" } + devices.filter { $0 != "0deg" }
        for (i, first) in ordered.enumerated() {
            for second in ordered.dropFirst(i + 1) {
                let a = traces.filter { $0.device == first }
                let b = traces.filter { $0.device == second }
                // No arbitrary choice or averaging of repeated sweeps.
                guard a.count == 1, b.count == 1,
                      sweeps.filter({ $0.device == first || $0.device == second }).count == 2,
                      let match = aligned(a[0], b[0]) else { continue }
                var result = Pair(devices: [first, second])
                if harmonic == 3 {
                    if let left = windowVolts(first, sweeps), let right = windowVolts(second, sweeps),
                       (right - left).isFinite { result.deltaVolts = right - left }
                } else {
                    result.correlation = match.correlation
                    if harmonic == 1 {
                        result.mismatch = match.mismatch
                        result.passes = match.correlation >= Screening.current.minimumCorrelation
                            && match.mismatch <= Screening.current.maximumMismatch
                    }
                }
                pairs.append(result)
            }
        }
        return Self(component: SignalComponent.carrying(harmonic: harmonic) == .y ? "Y" : "X", traces: traces, pairs: pairs,
                    screening: harmonic == 1 ? .current : nil)
    }

    /// The window average that Workbench gives for this sweep: read on the loop with its linear background removed,
    /// so that a sloped background does not enter the difference.
    private static func windowVolts(_ device: String, _ sweeps: [Sweep]) -> Double? {
        guard let sweep = sweeps.first(where: { $0.device == device }) else { return nil }
        return ThreeOmegaLoopExtraction.windowAverage(field: sweep.field, loop: sweep.processed.map { $0 * sweep.currentRmsA }).value
    }

    /// Interpolate within each scan direction on the union of measured fields. Never extrapolate,
    /// pair across a turning point, or rank a partial, flat or multi-cycle sweep.
    private static func aligned(_ a: Trace, _ b: Trace) -> (correlation: Double, mismatch: Double)? {
        let left = Figures.branches(field: a.fieldT)
        let right = Figures.branches(field: b.fieldT)
        var x: [Double] = [], y: [Double] = []
        for (u, v) in [(left.up, right.up), (left.down, right.down)] {
            guard u.count == 1, v.count == 1 else { return nil }
            let p = u[0].sorted { a.fieldT[$0] < a.fieldT[$1] }
            let q = v[0].sorted { b.fieldT[$0] < b.fieldT[$1] }
            let hx = p.map { a.fieldT[$0] }, hy = q.map { b.fieldT[$0] }
            guard let xl = hx.first, let xh = hx.last, let yl = hy.first, let yh = hy.last,
                  max(xl, yl) < 0, min(xh, yh) > 0,
                  abs(xl - yl) <= 0.001, abs(xh - yh) <= 0.001,
                  Set(hx).count == hx.count, Set(hy).count == hy.count else { return nil }
            let grid = Set(hx + hy).filter { $0 >= max(xl, yl) && $0 <= min(xh, yh) }.sorted()
            guard grid.count >= 3 else { return nil }
            x += interpolate(grid, hx, p.map { a.volts[$0] })
            y += interpolate(grid, hy, q.map { b.volts[$0] })
        }
        let xm = Figures.mean(x), ym = Figures.mean(y)
        var xx = 0.0, yy = 0.0, xy = 0.0, error = 0.0
        for (i, j) in zip(x, y) {
            let dx = i - xm, dy = j - ym
            xx += dx * dx
            yy += dy * dy
            xy += dx * dy
            error += (dx - dy) * (dx - dy)
        }
        guard let xmax = x.max(), let xmin = x.min(), let ymax = y.max(), let ymin = y.min(),
              xx > 0, yy > 0 else { return nil }
        let r = xy / (sqrt(xx) * sqrt(yy))
        let mismatch = sqrt(error / Double(x.count)) / ((xmax - xmin + (ymax - ymin)) / 2)
        guard r.isFinite, mismatch.isFinite else { return nil }
        return (max(-1, min(1, r)), mismatch)
    }

    private static func interpolate(_ grid: [Double], _ field: [Double], _ volts: [Double]) -> [Double] {
        var hi = 1
        return grid.map { h in
            while hi < field.count - 1 && field[hi] < h { hi += 1 }
            let f = (h - field[hi - 1]) / (field[hi] - field[hi - 1])
            return volts[hi - 1] + f * (volts[hi] - volts[hi - 1])
        }
    }
}
