import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// Research Contract v1 (#666, #681): one fixed synthetic example goes through the standard 3ω figure set
/// (`ThreeOmegaStandardFigureRun`) and the topic store (`ResearchTopicService`), and every JSON it produces must match
/// the stored golden `TestData/ResearchContract/research-contract-v1.json`. The figure set's report is decoded as the store's figure-set
/// input on the way, so the two parts cannot drift apart silently. Run on every pull request by Controls Contract Guard.
///
/// Generated IDs, times, the app version and the content digest vary from run to run; they are replaced by stable
/// names before comparing. Arrays of records are compared as sets (their order is not part of the contract), and numbers
/// within a relative 1e-9. A real change to the contract updates the golden in the same pull request
/// (`SPINLAB_UPDATE_CONTRACT_GOLDEN=1 swift test --filter ResearchContractGoldenTests`) and says why.
@Suite("Research Contract v1 golden", .rulesGlobalState)
struct ResearchContractGoldenTests {
    typealias R = P5bThreeOmegaStandardReadTests
    typealias T = ThreeOmegaReadOnlyAnalysisTests

    static let goldenURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "TestData/ResearchContract/research-contract-v1.json", directoryHint: .notDirectory)
    static let varying: Set<String> = ["createdAt", "contentDigest", "appVersion", "elapsedSeconds", "budget"]

    @Test("The fixed example produces exactly the golden Contract v1 JSON")
    func goldenContract() throws {
        let actual = try Self.produce()
        let text = Self.format(actual) + "\n"
        let update = ProcessInfo.processInfo.environment["SPINLAB_UPDATE_CONTRACT_GOLDEN"] == "1"
        guard !update, let goldenData = try? Data(contentsOf: Self.goldenURL) else {
            try FileManager.default.createDirectory(at: Self.goldenURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: Self.goldenURL, options: .atomic)
            // In the message, so a run without a Mac at hand (Cloud Test) still hands the new golden over: raw deflate, base64
            // (`python3 -c "import base64,zlib,sys; print(zlib.decompress(base64.b64decode(sys.argv[1]), -15).decode())" <text>`).
            let packed = ((try? (Data(text.utf8) as NSData).compressed(using: .zlib)) as Data?)?.base64EncodedString() ?? ""
            Issue.record("Golden written to \(Self.goldenURL.path); review it, commit it and run again. CONTRACT-GOLDEN \(packed) END")
            return
        }
        let golden = try JSONSerialization.jsonObject(with: goldenData)
        var differences: [String] = []
        Self.compare(Self.normalize(golden, names: [:]), actual, path: "$", into: &differences)
        #expect(differences.isEmpty, """
            Research Contract v1 output differs from the golden (\(differences.count) difference(s)):
            \(differences.prefix(25).joined(separator: "\n"))
            If the change is intended, update TestData/ResearchContract/research-contract-v1.json in this pull request \
            (SPINLAB_UPDATE_CONTRACT_GOLDEN=1) and tell every reader of the contract (web pages, export, agents) in it.
            """)
    }

    // MARK: The fixed example

    /// One Sample: 0° twice (a repeated sweep), 30° with 1ω/2ω/3ω, 60° with 3ω only (hand computation in
    /// `ThreeOmegaReadOnlyAnalysisTests`). Figure set → figures.json → a saved first update of a new topic.
    static func produce() throws -> Any {
        let base = T()
        let e = try R.env(); defer { R.P.cleanup(e) }
        let a = try base.add(e, device: "0deg", csv: T.csv())
        let repeated = try base.add(e, device: "0deg", csv: T.csv(salt: 1))
        let b = try base.add(e, device: "30deg", csv: T.csv())
        let c = try base.add(e, device: "60deg", csv: T.csv(harmonics: ["3", "3", "3"], instruments: ["10"]))

        let scratch = FileManager.default.temporaryDirectory.appending(path: "SpinLab_contract_\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let figuresFolder = scratch.appending(path: "figures-run", directoryHint: .isDirectory)
        let report = try ThreeOmegaStandardFigureRun.run(
            selection: .init(sampleUIDs: [e.s.uidA]), request: .init(views: ThreeOmegaStandardFigureSet.View.allCases, versusTemperature: true),
            rootURL: e.root, service: e.service, outputFolder: figuresFolder
        )
        // Part B's report is part A's figure-set input, field for field (the contract says so): decode it as one.
        let reportData = try Data(contentsOf: figuresFolder.appending(path: ThreeOmegaStandardFigureRun.reportFileName))
        var set = try JSONDecoder().decode(ResearchFigureSet.self, from: reportData)
        set.schema = ResearchContract.figureSetSchema
        try ResearchTopicStore.makeEncoder().encode(set).write(to: figuresFolder.appending(path: "figures.json"))

        let fit30 = try #require(report.figures.first { $0.kind == "loopOverlay" && $0.view == "fit" && $0.harmonic == 3 && $0.devices?.contains("30deg") == true })
        let draft = ResearchDraft(
            topic: .init(id: nil, title: "3ω R_AHE of the contract example", question: "Is the 3ω R_AHE of the 30° device 2 mΩ at 30 K and 2 mA?"),
            kind: .newMeasurement, title: "Contract example", summary: "The 30° device gives 2 mΩ, as the hand computation says.",
            author: .init(kind: "agent", name: "contract-golden"),
            claims: [.init(id: "c1", text: "R_AHE(3ω) of the 30° device is 2 mΩ.", state: .supported, change: .new,
                           scope: "30 K, 2 mA", limits: ["one Sample"], evidence: ["e1"])],
            synthesis: .init(known: [.init(updateID: nil, claimID: "c1")], next: ["Measure a second Sample."]),
            evidence: [.init(id: "e1", sampleUID: e.s.uidA, sample: nil, device: "30deg", harmonic: 3, temperatureK: 30, currentRmsA: 0.002,
                             frequencyHz: nil, datasets: [.init(id: b.dataset, revision: 1)], quantity: "R_AHE", method: "HFE",
                             value: 0.002, unit: "Ω", figures: [fit30.id])]
        )
        let leaseFolder = scratch.appending(path: "lease", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: leaseFolder)
        #expect(lease.acquire(rootURL: e.root) == .writable)
        defer { lease.release() }
        let saved = try ResearchTopicService(rootURL: e.root, assets: e.service, lease: lease).save(draft: draft, figuresFolder: figuresFolder)
        #expect(saved.state == "saved", "\(saved.problems)")
        let topicID = try #require(saved.topicID), updateID = try #require(saved.updateID)

        let store = e.root.appending(path: "records/research/\(topicID)", directoryHint: .isDirectory)
        let updateFolder = store.appending(path: "updates/\(updateID)", directoryHint: .isDirectory)
        func json(_ url: URL) throws -> Any { try JSONSerialization.jsonObject(with: Data(contentsOf: url)) }
        var figureData: [String: Any] = [:]
        for figure in report.figures {
            figureData[figure.id] = try json(updateFolder.appending(path: "figures/\(figure.id).json"))
        }
        let produced: [String: Any] = [
            "figureSetReport": try json(figuresFolder.appending(path: ThreeOmegaStandardFigureRun.reportFileName)),
            "topic": try json(store.appending(path: "topic.json")),
            "update": try json(updateFolder.appending(path: "update.json")),
            "figureData": figureData,
        ]

        // Stable names for everything generated.
        var names: [String: String] = [e.s.uidA: "smp_A", topicID: "top_1", updateID: "upd_1"]
        // The repeated 0° sweeps are numbered #1, #2 in Dataset ID order, and the IDs are new every run: name them in that order.
        let zeros = [a, repeated].sorted { $0.dataset < $1.dataset }
        for (label, item) in [("0deg_1", zeros[0]), ("0deg_2", zeros[1]), ("30deg", b), ("60deg", c)] {
            names[item.dataset] = "dst_\(label)"
            names[item.source] = "src_\(label)"
        }
        for figure in report.figures {
            let t = figure.temperatureK.map { String(format: "%.0fK", $0) } ?? "allT"
            names[figure.id] = "fig_\(figure.kind)_\(figure.view)_\(figure.harmonic)w_\((figure.devices ?? [figure.device ?? "all"]).joined(separator: "+"))_\(t)"
        }
        #expect(Set(names.values).count == names.count, "stable names collide: \(names)")
        return normalize(produced, names: names)
    }

    // MARK: Normalising and comparing

    static func normalize(_ value: Any, names: [String: String], key: String? = nil) -> Any {
        if let key, varying.contains(key) { return "<varies>" }
        switch value {
        case let object as [String: Any]:
            var out: [String: Any] = [:]
            for (k, v) in object { out[rename(k, names)] = normalize(v, names: names, key: k) }
            return out
        case let array as [Any]:
            let items = array.map { normalize($0, names: names) }
            // A list of numbers is a curve: its order is the data. Any other list is compared as a set.
            if items.allSatisfy({ $0 is NSNumber && !isBool($0) }) { return items }
            return items.sorted { format($0) < format($1) }
        case let text as String:
            return rename(text, names)
        default:
            return value
        }
    }

    static func rename(_ text: String, _ names: [String: String]) -> String {
        var out = text
        // Longest first, so an ID that contains another is replaced whole.
        for (from, to) in names.sorted(by: { $0.key.count > $1.key.count }) where out.contains(from) {
            out = out.replacingOccurrences(of: from, with: to)
        }
        return out
    }

    static func isBool(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func compare(_ expected: Any, _ actual: Any, path: String, into differences: inout [String]) {
        switch (expected, actual) {
        case let (e as [String: Any], a as [String: Any]):
            for key in Set(e.keys).union(a.keys).sorted() {
                switch (e[key], a[key]) {
                case let (ev?, av?): compare(ev, av, path: "\(path).\(key)", into: &differences)
                case (nil, _?): differences.append("\(path).\(key): new field, not in the golden")
                case (_?, nil): differences.append("\(path).\(key): missing, the golden has it")
                default: break
                }
            }
        case let (e as [Any], a as [Any]):
            guard e.count == a.count else {
                differences.append("\(path): \(a.count) items, the golden has \(e.count)")
                return
            }
            for (index, pair) in zip(e, a).enumerated() { compare(pair.0, pair.1, path: "\(path)[\(index)]", into: &differences) }
        case let (e as NSNumber, a as NSNumber) where !isBool(e) && !isBool(a):
            let x = e.doubleValue, y = a.doubleValue
            if abs(x - y) > 1e-9 * max(abs(x), abs(y)) + 1e-15 { differences.append("\(path): \(y), the golden has \(x)") }
        default:
            if format(expected) != format(actual) { differences.append("\(path): \(format(actual)), the golden has \(format(expected))") }
        }
    }

    /// Readable, stable JSON: sorted keys, one field per line, a list of numbers on one line.
    static func format(_ value: Any, indent: String = "") -> String {
        let inner = indent + "  "
        switch value {
        case let object as [String: Any]:
            guard !object.isEmpty else { return "{}" }
            let fields = object.keys.sorted().map { "\(inner)\(scalar($0)): \(format(object[$0]!, indent: inner))" }
            return "{\n" + fields.joined(separator: ",\n") + "\n\(indent)}"
        case let array as [Any]:
            guard !array.isEmpty else { return "[]" }
            if array.allSatisfy({ !($0 is [String: Any]) && !($0 is [Any]) }) {
                return "[" + array.map { format($0) }.joined(separator: ", ") + "]"
            }
            return "[\n" + array.map { inner + format($0, indent: inner) }.joined(separator: ",\n") + "\n\(indent)]"
        default:
            return scalar(value)
        }
    }

    static func scalar(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if isBool(value) { return (value as! NSNumber).boolValue ? "true" : "false" }
        if let number = value as? NSNumber {
            let double = number.doubleValue
            if double == double.rounded(), abs(double) < 1e15 { return String(Int64(double)) }
            return "\(double)"
        }
        let data = try! JSONSerialization.data(withJSONObject: [value], options: [.withoutEscapingSlashes])
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }
}
