import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabDomain

private struct ComparisonCounts: Equatable {
    let files: Int
    var equal = 0
    var differ = 0
    var v2Refused = 0
    var v1Failed = 0
    var unreadable = 0
    var notStandardized = 0
    var noMeta = 0

    // No current exception list is established for an arbitrary SPINLAB_REAL_3W_DIR.
    var isComplete: Bool {
        equal > 0 && self == ComparisonCounts(files: files, equal: files)
    }
}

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

    @Test("Every real LVM gives the same RAHE, Hc, V3ω and I_rms via both routes",
          .enabled(if: directory != nil, "SPINLAB_REAL_3W_DIR not set; real-file comparison skipped"))
    func compare() throws {
        let path = try #require(Self.directory)
        try #require(!path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let walker = try #require(FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil, errorHandler: { _, error in
                Issue.record("Failed to enumerate real 3ω files: \(error)")
                return false
            }
        ))
        var files: [URL] = []
        for case let url as URL in walker where url.pathExtension.lowercased() == "lvm" && url.path.contains("/3w/") {
            files.append(url)
        }
        try #require(!files.isEmpty, "No LVM files found under a 3w folder")
        let counts = try Self.compare(files: files.sorted { $0.path < $1.path })
        #expect(counts.isComplete, "Incomplete 3ω parity: \(counts)")
    }

    fileprivate static func compare(files: [URL]) throws -> ComparisonCounts {
        let e = try P5bThreeOmegaStandardReadTests.env(); defer { P2a.cleanup(e) }
        var equal = 0, differ: [String] = [], v2Refused: [String: Int] = [:], v1Failed = 0, unreadable = 0, notStandardized = 0, noMeta = 0
        for url in files {
            let name = url.lastPathComponent
            guard let t = Self.temperature(of: name), let current = Self.peakCurrentMilliamp(of: name) else { noMeta += 1; continue }
            guard let bytes = try? Data(contentsOf: url) else { unreadable += 1; continue }
            let file = try? ThreeOmegaLVMParser().parse(fileURL: url, temperatureOverride: t, kindOverride: .fieldSweep)
            let conditions = P5bThreeOmegaStandardReadTests.conditions(temperature: String(t), current: String(current))
            let resolved: ResolvedMeasurement
            do {
                resolved = try P5bThreeOmegaStandardReadTests.dataset(e, lvm: bytes, conditions: conditions)
            } catch is P5bThreeOmegaStandardReadTests.NotStandardized {
                notStandardized += 1
                print("[P5b real 3ω] not standardized: \(name)")
                continue
            }
            do {
                let (v2, reading) = try P5bThreeOmegaStandardReadTests.v2Result(resolved)
                guard var file else { v1Failed += 1; continue }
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
        let counts = ComparisonCounts(
            files: files.count, equal: equal, differ: differ.count, v2Refused: v2Refused.values.reduce(0, +),
            v1Failed: v1Failed, unreadable: unreadable, notStandardized: notStandardized, noMeta: noMeta
        )
        print("[P5b real 3ω] \(counts) refusals=\(v2Refused)")
        for name in differ.prefix(20) { print("[P5b real 3ω] differs: \(name)") }
        return counts
    }
}

@Suite("3ω comparison coverage")
struct ThreeOmegaComparisonCoverageTests {
    @Test("A nonempty scan must include actual comparisons")
    func missingComparisons() {
        #expect(!ComparisonCounts(files: 0).isComplete)
        #expect(!ComparisonCounts(files: 1, noMeta: 1).isComplete)
        #expect(!ComparisonCounts(files: 2, equal: 1).isComplete)
        #expect(!ComparisonCounts(files: 1, equal: 1, unreadable: 1).isComplete)
    }

    @Test("Nine matching inputs cannot hide a tenth failure")
    func partialCoverage() {
        #expect(!ComparisonCounts(files: 10, equal: 9, v2Refused: 1).isComplete)
        #expect(!ComparisonCounts(files: 10, equal: 9, unreadable: 1).isComplete)
        #expect(!ComparisonCounts(files: 10, equal: 9, notStandardized: 1).isComplete)
        #expect(!ComparisonCounts(files: 10, equal: 9, noMeta: 1).isComplete)
        #expect(!ComparisonCounts(files: 10, equal: 9, v1Failed: 1).isComplete)
        #expect(!ComparisonCounts(files: 10, equal: 9, differ: 1).isComplete)
        #expect(ComparisonCounts(files: 10, equal: 10).isComplete)
    }

    @Test("Historical counts alone cannot identify exceptions in a new scan")
    func historicalCounts() {
        // PR #390 at e8d35107, including the 15 wider layouts from #389.
        let historical = ComparisonCounts(files: 824, equal: 797, notStandardized: 23, noMeta: 4)
        #expect(!historical.isComplete)
        #expect(!ComparisonCounts(files: 824, equal: 796, notStandardized: 24, noMeta: 4).isComplete)
    }

    @Test("The real comparison loop distinguishes a match, a missing file and a refused Dataset")
    func syntheticFiles() throws {
        typealias Fixture = P5bThreeOmegaStandardReadTests
        let fields = Fixture.fieldsOe()
        let good = try WP1SourceIngestTests.writeFile(Fixture.lvm(fields), name: "sample_1mA_10K_good.lvm")
        let folder = good.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let bad = folder.appendingPathComponent("sample_1mA_10K_bad.lvm")
        let matched = try P5bThreeOmegaRealDataTests.compare(files: [good])
        #expect(matched.isComplete)
        let missing = try P5bThreeOmegaRealDataTests.compare(files: [good, bad])
        #expect(missing == ComparisonCounts(files: 2, equal: 1, unreadable: 1))
        #expect(!missing.isComplete)
        try Fixture.lvm(Array(fields.prefix(4))).write(to: bad)
        let refused = try P5bThreeOmegaRealDataTests.compare(files: [good, bad])
        #expect(refused == ComparisonCounts(files: 2, equal: 1, notStandardized: 1))
        #expect(!refused.isComplete)
    }
}
