import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

/// Task 11 P5b §2 (6): read-only V1 vs V2 comparison on real 3ω LVM files. Runs only when
/// `SPINLAB_REAL_3W_DIR` names a folder (searched recursively for `*.lvm` under a `3w` folder); it never writes to it:
/// each file is read for V1 straight from disk and copied into a throw-away synthetic Library for V2.
@Suite("3ω real data, V1 against V2")
struct P5bThreeOmegaRealDataTests {
    private static let directory = ProcessInfo.processInfo.environment["SPINLAB_REAL_3W_DIR"]

    private static func temperature(of name: String) -> Double? {
        for pattern in [#"_T_([0-9.]+) ?K"#, #"_([0-9.]+)K_"#] {
            if let r = name.range(of: pattern, options: .regularExpression) {
                let digits = name[r].replacingOccurrences(of: "_T_", with: "").replacingOccurrences(of: "K", with: "")
                    .replacingOccurrences(of: "_", with: "").trimmingCharacters(in: .whitespaces)
                if let v = Double(digits) { return v }
            }
        }
        return nil
    }

    /// Peak current in mA from `_2mA_` or `Iac_0.000500 A` (the drive is an AC amplitude).
    private static func peakCurrentMilliamp(of name: String) -> Double? {
        if let r = name.range(of: #"_([0-9.]+)mA_"#, options: .regularExpression) {
            return Double(name[r].replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "mA", with: ""))
        }
        if let r = name.range(of: #"Iac_([0-9.]+) ?A"#, options: .regularExpression) {
            let t = name[r].replacingOccurrences(of: "Iac_", with: "").replacingOccurrences(of: "A", with: "").trimmingCharacters(in: .whitespaces)
            return Double(t).map { $0 * 1e3 }
        }
        return nil
    }

    @Test("Every real LVM that both routes read gives the same RAHE, Hc, V3ω and I_rms", .enabled(if: directory != nil))
    func compare() throws {
        let root = URL(fileURLWithPath: try #require(Self.directory), isDirectory: true)
        var files: [URL] = []
        if let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in walker where url.pathExtension.lowercased() == "lvm" && url.path.contains("/3w/") { files.append(url) }
        }
        files.sort { $0.path < $1.path }
        let e = try P5bThreeOmegaStandardReadTests.env(); defer { P2a.cleanup(e) }
        var equal = 0, differ: [String] = [], v2Refused: [String: Int] = [:], v1Only = 0, unreadable = 0, noMeta = 0
        for url in files {
            let name = url.lastPathComponent
            guard let t = Self.temperature(of: name), let current = Self.peakCurrentMilliamp(of: name) else { noMeta += 1; continue }
            guard let bytes = try? Data(contentsOf: url) else { unreadable += 1; continue }
            let file = try? ThreeOmegaLVMParser().parse(fileURL: url, temperatureOverride: t, kindOverride: .fieldSweep)
            let conditions = P5bThreeOmegaStandardReadTests.conditions(temperature: String(t), current: String(current))
            guard let resolved = try? P5bThreeOmegaStandardReadTests.dataset(e, lvm: bytes, conditions: conditions) else {
                unreadable += 1
                print("[P5b real 3ω] not standardized: \(name)")
                continue
            }
            do {
                let (v2, reading) = try P5bThreeOmegaStandardReadTests.v2Result(resolved)
                guard var file else { v1Only += 1; continue }
                // The standard file stores the current in mA, so it comes back with a last-digit rounding.
                // Hc breaks ties between samples lying exactly on the loop's mid-level on that digit, so both
                // routes are compared at one current, after checking that their currents are the same.
                let sameCurrent = abs(file.iRms - v2.iRms) <= 1e-12 * file.iRms
                if sameCurrent { file.iRms = v2.iRms }
                let v1 = ThreeOmegaFitUseCase().process(file: file, deviceOverride: "30deg")
                if sameCurrent, P5bThreeOmegaStandardReadTests.same(v1, v2) { equal += 1 } else {
                    differ.append(name)
                    print("[P5b real 3ω] \(name): rahe \(String(describing: v1.rahe1omega)) / \(String(describing: v2.rahe1omega)); hc1 \(String(describing: v1.hc1omega)) / \(String(describing: v2.hc1omega)); hc3 \(String(describing: v1.hc3omega)) / \(String(describing: v2.hc3omega)); v3 \(String(describing: v1.v3omegaFit)) / \(String(describing: v2.v3omegaFit)); irms \(String(describing: v1.iRms)) / \(String(describing: v2.iRms)); n \(v1.hField.count) / \(v2.hField.count); T \(v1.temperatureK) / \(v2.temperatureK)")
                }
                _ = reading
            } catch {
                v2Refused["\(error)", default: 0] += 1
            }
        }
        print("[P5b real 3ω] files=\(files.count) equal=\(equal) differ=\(differ.count) v2Refused=\(v2Refused) v1Failed=\(v1Only) unreadable=\(unreadable) noMeta=\(noMeta)")
        for name in differ.prefix(20) { print("[P5b real 3ω] differs: \(name)") }
        #expect(differ.isEmpty)
        // Not vacuous: nearly every file whose name carries temperature and current must be read by both routes and agree.
        let comparable = files.count - noMeta
        #expect(files.count > 0 && Double(equal) >= 0.9 * Double(comparable), "equal \(equal) of \(comparable)")
        #expect(equal + differ.count + v2Refused.values.reduce(0, +) + v1Only + unreadable + noMeta == files.count)
    }
}
