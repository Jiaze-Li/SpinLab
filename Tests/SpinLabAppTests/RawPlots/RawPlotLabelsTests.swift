import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #910: what stands beside every raw-value plot for the overview page: the curve as recorded, the labels with where each
/// came from, ΔR and the size of the loop against its scatter. Read back as JSON, the way the export reads it.
@Suite("Raw plot labels and curves", .isolatedWriteLease)
struct RawPlotLabelsTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias Object = [String: Any]

    private func draw(_ e: P2a.Env) throws {
        let report = try RawPlotCommand.draw(.init(), libraryRoot: e.root, lease: .shared)
        #expect(report.state == "done" && report.failed.isEmpty)
    }

    private func json(_ e: P2a.Env, _ folder: String, _ source: String) throws -> Object {
        let url = e.root.appending(path: "_spinlab/raw_plots/\(folder)/\(e.s.uidA)/\(source).json")
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object)
    }

    private func plots(_ e: P2a.Env, _ source: String) throws -> [Object] { try #require(try json(e, "index", source)["plots"] as? [Object]) }

    private func plot(_ e: P2a.Env, _ source: String, _ signal: String) throws -> Object {
        try #require(try plots(e, source).first { $0["signal"] as? String == signal })
    }

    private func curve(_ e: P2a.Env, _ source: String, _ plot: Object) throws -> (x: [Double], y: [Double]) {
        let curves = try #require(try json(e, "curves", source)["curves"] as? [Object])
        let one = try #require(curves.first { $0["id"] as? String == plot["id"] as? String })
        return (try #require(one["x"] as? [Double]), try #require(one["y"] as? [Double]))
    }

    private func close(_ a: [Double], _ b: [Double]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= 1e-9 * max(abs($0), abs($1), 1e-300) } }

    @Test("Every curve is the recorded column, point by point; X stays X and Y stays Y")
    func curvesAreTheRecordedNumbers() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let fields = R.fieldsOe(), signals = R.signals(fields)
        let source = try R.dataset(e, csv: R.csv(fields), conditions: R.conditions()).identity.sourceID
        try draw(e)
        for (signal, component, expected) in [
            ("sr830_8_x_v", "x", signals.v1), ("sr830_10_x_v", "x", signals.v3), ("sr830_9_y_v", "y", signals.v1.map { $0 * 0.1 }),
        ] {
            let plot = try plot(e, source, signal)
            #expect(plot["component"] as? String == component)
            let curve = try curve(e, source, plot)
            #expect(close(curve.x, fields.map { $0 / 10_000 }), "\(signal): the field in tesla")
            #expect(close(curve.y, expected), "\(signal): the voltage in volt")
        }
        let other = try plot(e, source, "sr830_10_y_v")
        #expect(other["component"] as? String == "y")
        #expect(!close(try curve(e, source, other).y, signals.v3), "the quiet component is not the signal")
    }

    @Test("ΔR is the window average the 3ω analysis gives for the same sweep, per harmonic")
    func deltaIsTheAnalysis() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let resolved = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions())
        try draw(e)
        for (harmonic, signal) in [(3, "sr830_10_x_v"), (2, "sr830_9_y_v")] {
            let (analysis, _) = try R.v2Result(resolved, harmonic: harmonic)
            let loop = try #require(try plot(e, resolved.identity.sourceID, signal)["loop"] as? Object)
            let height = try #require(loop["height"] as? Double)
            #expect(loop["unit"] as? String == "Ω")
            #expect(abs(height - analysis.v3omegaWindow / analysis.iRms) <= 1e-6 * abs(height))
        }
        let (analysis, _) = try R.v2Result(resolved)
        let first = try #require(try plot(e, resolved.identity.sourceID, "sr830_8_x_v")["loop"] as? Object)
        #expect(abs((first["height"] as? Double ?? 0) - (analysis.rahe1omegaWA ?? .nan)) <= 1e-6)
    }

    @Test("Labels say where they came from: the file's own columns, its name, or a person")
    func labelOrigins() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let source = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions()).identity.sourceID
        try draw(e)
        let origins = try #require(try plot(e, source, "sr830_10_x_v")["origins"] as? [String: String])
        #expect(origins == ["device": "person", "temperature": "file", "current": "file", "harmonic": "file"])
        #expect(try json(e, "index", source)["device"] as? String == "30deg")
    }

    @Test("An old 3ω file without a mapping: the second lock-in is 3ω by the file name and marked; a silent first one is no 1ω")
    func oldFiles() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        func ingest(_ bytes: Data, _ name: String) throws -> String {
            let source = try P5aLVMDispositionTests.ingest(e, bytes, name: name, disposition: .declined)
            _ = try? P2a.standardize(e, source, name: name, adapter: ZurichLVMStandardizationAdapter())
            return source
        }
        let good = try ingest(R.lvm(R.fieldsOe()), "SL1_30deg_3w_10K.lvm")
        let unnamed = try ingest(R.lvm(R.fieldsOe(), v3Scale: 2), "SL1_30deg_10K.lvm")
        try draw(e)
        let first = try plot(e, good, "1st X"), second = try plot(e, good, "2nd X")
        #expect(first["harmonic"] as? Int == 1 && second["harmonic"] as? Int == 3)
        #expect((second["origins"] as? [String: String])?["harmonic"] == "fileName")
        #expect((second["review"] as? [String])?.contains { $0.contains("文件名") && $0.contains("还没确认") } == true)
        #expect(try plots(e, unnamed).allSatisfy { $0["harmonic"] == nil }, "without 3w in the name nothing is assumed")
    }

    @Test("A silent first lock-in of an old 3ω file is never called 1ω")
    func silentFirstLockIn() throws {
        var table = try RawPlotTable(.legacyUnmapped(RawPlotRulesTests.lvm(rows: 41, first: 2e-6)), channels: nil)
        table.nameHarmonic(fromFileName: "S_30deg_3w_10K.lvm")
        #expect(table.signals.map(\.harmonic) == [nil, nil, 3, 3])
    }

    @Test("The loop is compared with the point-to-point scatter; a half sweep has no ΔR and says why")
    func scatter() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let quiet = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions()).identity.sourceID
        // The same loop with a 1e-7 V zigzag on 3ω: as large as the loop itself.
        let text = String(decoding: R.csv(R.fieldsOe()), as: UTF8.self).components(separatedBy: "\n")
        let column = try #require(text[0].trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: ",").firstIndex(of: "sr830_10_x_v"))
        let noisyText = text.enumerated().map { row, line -> String in
            var cells = line.components(separatedBy: ",")
            guard row > 0, cells.count > column, let value = Double(cells[column]) else { return line }
            cells[column] = R.g(value + [1e-7, -1e-7, 0.5e-7, -0.4e-7][row % 4])
            return cells.joined(separator: ",")
        }.joined(separator: "\n")
        let noisy = try R.dataset(e, csv: Data(noisyText.utf8), conditions: R.conditions()).identity.sourceID
        let half = try R.dataset(e, csv: R.csv(Array(R.fieldsOe().prefix(24))), conditions: R.conditions()).identity.sourceID
        try draw(e)
        func ratio(_ source: String) throws -> Double? { (try plot(e, source, "sr830_10_x_v")["loop"] as? Object)?["ratio"] as? Double }
        #expect(try #require(try ratio(quiet)) > 20)
        #expect(try #require(try ratio(noisy)) < 5)
        let none = try #require(try plot(e, half, "sr830_10_x_v")["loop"] as? Object)
        #expect(none["height"] == nil && (none["absent"] as? String)?.isEmpty == false)
    }

    @Test("Two currents in one file stay two curves with their own current")
    func currentsStayApart() throws {
        let fields = R.fieldsOe()
        let lines = String(decoding: R.csv(fields), as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        let current = try #require(lines[0].components(separatedBy: ",").firstIndex(of: "6221_current_rms_ma"))
        let second = lines.dropFirst().map { line -> String in
            var cells = line.components(separatedBy: ","); cells[current] = "2"
            return cells.joined(separator: ",")
        }
        let e = try R.env(); defer { P2a.cleanup(e) }
        let bytes = Data(((lines + second).joined(separator: "\r\n") + "\r\n").utf8)
        let source = try R.dataset(e, csv: bytes, conditions: R.conditions()).identity.sourceID
        try draw(e)
        let third = try plots(e, source).filter { $0["signal"] as? String == "sr830_10_x_v" }
        #expect(third.count == 2)
        #expect(Set(third.compactMap { ($0["currentMA"] as? Double).map { ($0 * 10).rounded() } }).count == 2)
        #expect(try third.allSatisfy { try curve(e, source, $0).x.count == fields.count })
    }

    @Test("A plot whose curve is gone is drawn again; the curves leave with their record")
    func curvesFollowTheRecord() throws {
        let e = try R.env(); defer { P2a.cleanup(e) }
        let source = try R.dataset(e, csv: R.csv(R.fieldsOe()), conditions: R.conditions()).identity.sourceID
        try draw(e)
        let url = e.root.appending(path: "_spinlab/raw_plots/curves/\(e.s.uidA)/\(source).json")
        try FileManager.default.removeItem(at: url)
        try draw(e)
        #expect(FileManager.default.fileExists(atPath: url.path))
        LibraryWriteLease.shared.acquire(rootURL: e.root)
        defer { LibraryWriteLease.shared.release() }
        #expect(try RawPlotStore(rootURL: e.root).removeRecords(notIn: []) == 1)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
