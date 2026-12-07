import Foundation
import Testing
@testable import SpinLabApp

/// Characterization (not a product change): how far Plane and Robust Plane land from a known
/// background plane as raised islands cover more of the field. 20 nm islands on a 64×64 grid.
@Suite("AFM Robust Plane vs Plane: island coverage characterization")
struct AFMRobustPlaneIslandCoverageTests {

    // 8×8-pixel blocks out of 64: 6 → 9.4%, 19 → 29.7%, 32 → 50%, 45 → 70.3%.
    private static let levels: [(label: String, blocks: Int)] = [("10%", 6), ("30%", 19), ("50%", 32), ("70%", 45)]

    private func row(_ label: String, _ s: AFMLevelingCharacterization.Synthetic) -> (plane: AFMLevelingCharacterization.PlaneError, robust: AFMLevelingCharacterization.PlaneError) {
        let p = AFMLevelingCharacterization.planeError(AFMLevelingCharacterization.plane, on: s)
        let r = AFMLevelingCharacterization.planeError(AFMLevelingCharacterization.robust, on: s)
        func f(_ v: Double) -> String { String(format: "%9.4f", v) }
        print("[island-coverage] \(label) (actual \(String(format: "%.1f", s.coverage * 100))%)  Plane: rms \(f(p.rms)) max \(f(p.maxAbs)) bgBias \(f(p.backgroundBias))  |  Robust: rms \(f(r.rms)) max \(f(r.maxAbs)) bgBias \(f(r.backgroundBias))  nm")
        return (p, r)
    }

    @Test("coverage ≈10%: Robust error <= Plane error")
    func coverage10() {
        let s = AFMLevelingCharacterization.synthetic(islandBlocks: Self.levels[0].blocks)
        let (p, r) = row(Self.levels[0].label, s)
        #expect(r.rms <= p.rms, "robust \(r.rms) vs plane \(p.rms)")
    }

    @Test("coverage ≈30%: Robust error <= Plane error")
    func coverage30() {
        let s = AFMLevelingCharacterization.synthetic(islandBlocks: Self.levels[1].blocks)
        let (p, r) = row(Self.levels[1].label, s)
        #expect(r.rms <= p.rms, "robust \(r.rms) vs plane \(p.rms)")
    }

}
