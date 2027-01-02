import Foundation
import Testing
import AnalysisFramework
import AnalysisList
@testable import SpinLabApp
@testable import SpinLabCore

/// `tool <name> --sample`: from the name of a Sample to results, with no number copied by anybody. Synthetic loops as in
/// `AnalysisToolPublicationTests`.
@Suite("Analysis of a Sample", .rulesGlobalState)
struct AnalysisOfSamplesTests {
    typealias Lab = AnalysisToolPublicationTests.Lab

    func ask(_ lab: Lab, _ words: [String], of name: String = "symmetry") throws -> (answer: AnalysisOfSamples.Answer, exitCode: Int32) {
        var environment = InboxAgentCommandLine.Environment()
        environment.configureRules = { "seeded" }
        environment.isolation = nil
        environment.toolResultsFolder = lab.tools.folder
        environment.progress = { _ in }
        let ran = try InboxAgentCommandLine.run(
            command: "tool", arguments: ["SpinLab", "--inbox-agent", "tool", name] + words + ["--library", lab.world.e.root.path], environment: environment
        )
        return (try JSONDecoder().decode(AnalysisOfSamples.Answer.self, from: Data(try #require(ran.output).utf8)), ran.exitCode)
    }

    @Test("A Sample gives one result for each temperature and harmonic, each with its own rule, and it can be published as it is")
    func fromTheLibrary() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        let before = try (0..<6).map { try lab.measure($0 * 30, factor: 1 + 0.5 * cos(2 * Double($0) * .pi / 6), salt: $0) }
        let other = try lab.measure(180, factor: 1.5, salt: 20)
        let warm = try [(0, 1.0), (30, 1.2)].enumerated().map { try lab.measure($1.0, factor: $1.1, salt: 30 + $0, temperature: "60") }
        let alone = try lab.measure(0, factor: 1, salt: 40, temperature: "90")
        let unchanged = try ThreeOmegaReadOnlyAnalysisTests().snapshot(lab.world.e.root)

        let uid = lab.world.e.s.uidA
        let (answer, exitCode) = try ask(lab, ["--sample", uid])
        #expect(exitCode == 0 && answer.samples.map(\.uid) == [uid])
        #expect(answer.results.map { Array($0.conditions.prefix(2)) } == [1, 2, 3].flatMap { [["harmonic \($0)", "temperature 30 K"], ["harmonic \($0)", "temperature 60 K"]] }, "\(answer.results.map(\.conditions))")
        // Each harmonic with its own rule for half a turn.
        #expect(answer.results.map { $0.summary.contains { $0.contains("数值相同") } } == [true, true, false, false, true, true])
        let third = try #require(answer.results.first { $0.conditions.starts(with: ["harmonic 3", "temperature 30 K"]) })
        let report = try lab.tools.load(third.id).report
        #expect(report.state == "conclusion" && report.summary[0].hasPrefix("结论：2 重") && third.summary == report.summary && third.state == report.state && third.score == report.score, "\(report.summary)")
        // Every value with its Dataset and device; 180° is a second device of the direction 0°.
        #expect(Set(report.table.rows(of: "source")) == Set(before + [other]))
        #expect(Set(report.table.rows(of: "device")) == ["0deg", "30deg", "60deg", "90deg", "120deg", "150deg", "180deg"])
        #expect(answer.results.contains { Set((try? lab.tools.load($0.id))?.report.table.rows(of: "source") ?? []) == Set(warm) })
        // The only device at 90 K is in no result, and the answer says so for each harmonic.
        #expect(answer.leftOut.filter { $0.datasetID == alone }.map { $0.reason.contains("Only one direction was measured") } == [true, true, true])
        #expect(try ThreeOmegaReadOnlyAnalysisTests().snapshot(lab.world.e.root) == unchanged)

        // What it gives can go into a research update, each harmonic, also when nothing can be judged.
        let ids = answer.results.map(\.id)
        let stored = try lab.world.update(try lab.save(ids))
        #expect(stored.toolResults?.map(\.id) == ids && stored.toolResults?.map(\.conditions) == answer.results.map(\.conditions))
        #expect(stored.toolResults?.contains { $0.state == "cannotJudge" } == true)

        // Of a topic: its Samples, by the same way.
        let topic = try ask(lab, ["--topic", stored.topicID, "--harmonic", "3", "--temperature", "30"]).answer
        #expect(topic.results.map(\.id) == [third.id] && topic.samples.map(\.uid) == [uid])
    }

    @Test("A name finds its Samples; what cannot be found or has nothing to analyse is said")
    func names() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        _ = try lab.measure(0, factor: 1, salt: 1)
        let question = AnalysisOfSamples(analysis: try #require(analyses.first { $0.name == "symmetry" }), rootURL: lab.world.e.root, assets: lab.world.e.service)
        let named = try #require(try question.samples(named: lab.world.e.s.uidA).first)
        #expect(try question.samples(named: named.name.lowercased()).contains(named))
        for wrong in ["nobody", ""] { #expect(throws: AppError.self, "\(wrong)") { try question.samples(named: wrong) } }
        let (answer, exitCode) = try ask(lab, ["--sample", named.uid, "--harmonic", "3"])
        #expect(exitCode == 3 && answer.results.isEmpty && answer.leftOut.map(\.harmonic) == [3])
        #expect(throws: AppError.self) { try ask(lab, ["--sample", named.uid, "--harmonic", "4"]) }
        #expect(throws: AppError.self) { try ask(lab, ["--sample", named.uid, "--method", "best"]) }
    }

    @Test("A device keeps one curve over all temperatures when the recorded current and frequency differ by less than the tolerance")
    func oneCurve() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        typealias T = ThreeOmegaReadOnlyAnalysisTests
        /// One device over temperature; 1ω falls with it, as heating needs. A frequency that is no number was not recorded.
        func measure(_ device: String, _ kelvin: [Int], salt: Int, frequency: @escaping (Int) -> Double, current: (Int) -> Double = { _ in 2 }) throws {
            for (index, temperature) in kelvin.enumerated() {
                let csv = T.csv(instruments: ["8", "10"], salt: salt + index, temperature: "\(temperature)", current: current(index), scale: 1 - Double(temperature) / 200)
                _ = try lab.world.add(device, ThreeOmegaAnalysisFactsTests.edit(csv, set: ["6221_frequency_hz": { _ in frequency(index) }]), temperature: "\(temperature)")
            }
        }
        let seven = Array(stride(from: 10, through: 130, by: 20))
        try measure("0deg", seven, salt: 1, frequency: { $0 % 2 == 0 ? 317.27 : 317.3 }, current: { $0 % 3 == 0 ? 2 : 2.01 })
        try measure("0deg", [10, 30, 50], salt: 20, frequency: { _ in 417 })
        try measure("0deg", [10, 30, 50, 70], salt: 30, frequency: { _ in .nan })
        try measure("0deg", [10, 30, 50], salt: 40, frequency: { _ in 317.3 }, current: { _ in 1 })
        // Always the same frequency, but measured beside a device with another one at some temperatures only.
        try measure("30deg", seven, salt: 50, frequency: { _ in 317.3 })
        try measure("60deg", [50, 70, 90], salt: 60, frequency: { _ in 317.19 })

        let uid = lab.world.e.s.uidA
        let results = try ask(lab, ["--sample", uid], of: "heating").answer.results
        var curves: [String: Set<Double>] = [:]
        for result in results {
            let table = try lab.tools.load(result.id).report.table
            curves[result.conditions.joined(separator: ", "), default: []].formUnion(table.rows(of: "temperature_K").compactMap(Double.init).map { $0.rounded() })
        }
        let all = Set(seven.map(Double.init))
        #expect(results.count == curves.count && curves == [
            "device 0deg, current 0.002 A, frequency 317.19 Hz": all, "device 30deg, current 0.002 A, frequency 317.19 Hz": all,
            "device 60deg, current 0.002 A, frequency 317.19 Hz": [50, 70, 90], "device 0deg, current 0.002 A, frequency 417 Hz": [10, 30, 50],
            "device 0deg, current 0.002 A": [10, 30, 50, 70], "device 0deg, current 0.001 A, frequency 317.3 Hz": [10, 30, 50],
        ], "\(curves)")

        // The order in which the Library gives its sweeps changes nothing.
        let sweeps = try ThreeOmegaReadOnlyAnalysis.run(selection: .init(sampleUIDs: [uid]), rootURL: lab.world.e.root, service: lab.world.e.service).sweeps
        let heating = try #require(analyses.first { $0.name == "heating" })
        func reports(_ sweeps: [ThreeOmegaReadOnlyAnalysis.Sweep]) throws -> [AnalysisReport] {
            try heating.run(AnalysisLibraryTable.table(AnalysisLibraryTable.rows(sweeps, method: "HFE").filter { $0.value != nil }, for: heating)).reports
        }
        let once = try reports(sweeps)
        #expect(once.count == results.count)
        #expect(try reports(sweeps.reversed()) == once && reports(sweeps.sorted { ($0.device, -$0.temperatureK, $0.datasetID) < ($1.device, -$1.temperatureK, $1.datasetID) }) == once)
    }

    @Test("An analysis of whole sweeps gets every reading as the Dataset has it, also of a loop that has no R_AHE, and its result can be published")
    func sweeps() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        typealias T = ThreeOmegaReadOnlyAnalysisTests
        let good = try lab.measure(0, factor: 1, salt: 1)
        // 3 mV of 3ω that do not change with the field; nothing of a loop, so there is no R_AHE. One reading is missing.
        let bad = try lab.world.add("30deg", ThreeOmegaAnalysisFactsTests.edit(T.csv(salt: 2), set: ["sr830_10_x_v": { $0 == 5 ? .nan : 3e-3 }]))
        let alone = try lab.world.add("60deg", T.csv(harmonics: ["1", "2", "3"], instruments: ["10"], salt: 3))

        let (answer, exitCode) = try ask(lab, ["--sample", lab.world.e.s.uidA], of: "background")
        let result = try #require(answer.results.first), report = try lab.tools.load(result.id).report
        #expect(exitCode == 0 && answer.results.count == 1 && result.quantity == "V(H)" && result.summary == report.summary, "\(answer)")
        #expect(result.summary[0].hasPrefix("2 条 3ω 曲线，底子 D 最高 0.") && result.summary[0].contains("（30deg 30 K）") && result.summary.contains { $0.hasPrefix("没查 1 条，没有同时记录 1ω：60deg 30 K") }, "\(result.summary)")
        #expect(answer.leftOut.filter { $0.datasetID == alone }.map(\.harmonic) == [1] && answer.leftOut.allSatisfy { $0.datasetID == alone }, "\(answer.leftOut)")

        func readings(_ dataset: String, _ harmonic: String) -> [Int: Double] {
            let sources = report.table.rows(of: "source"), harmonics = report.table.rows(of: "harmonic")
            let points = report.table.rows(of: "point"), voltages = report.table.rows(of: "voltage_V")
            var found: [Int: Double] = [:]
            for row in sources.indices where sources[row] == dataset && harmonics[row] == harmonic {
                found[Int(Double(points[row]) ?? -1)] = Double(voltages[row])
            }
            return found
        }
        #expect(readings(good, "1.0") == Dictionary(uniqueKeysWithValues: T.fields.indices.map { ($0, T.loop($0, 8e-3, -4e-3)) }))
        #expect(readings(good, "3.0") == Dictionary(uniqueKeysWithValues: T.fields.indices.map { ($0, T.loop($0, 6e-6, -2e-6)) }))
        #expect(readings(bad, "3.0") == Dictionary(uniqueKeysWithValues: T.fields.indices.filter { $0 != 5 }.map { ($0, 3e-3) }))
        // A missing reading of one harmonic takes nothing from the other: point 5 of 1ω stays, and the analysis pairs the two by their point.
        #expect(Set(readings(bad, "1.0").keys) == Set(T.fields.indices))

        let stored = try lab.world.update(try lab.save([result.id])).toolResults?.first
        #expect(stored?.quantity == "V(H)" && stored?.summary == result.summary && Set(stored?.datasets?.map(\.id) ?? []) == [good, bad, alone])
    }

    private func addGrowth(_ sampleUID: String, batchID: String, fields: [GrowthRawField], root: URL, store: LibraryStore) throws {
        let submission = GrowthAppendSubmission(
            operationID: "op-\(UUID().uuidString.prefix(8))",
            batchID: batchID,
            growthTypeID: "pld",
            fields: fields,
            sampleUIDs: [sampleUID],
            origin: .historical(pldConventions: false),
            orderCheck: .acknowledged
        )
        try store.growth.commitGrowthAppend(submission, rootURL: root)
    }

    private func addSample(batchID: String, substrate: String, root: URL, store: LibraryStore) throws -> String {
        let made = try AssetTestSupport.makeSample(store: store, root: root, batch: batchID)
        let uid = try #require(made.sampleUID)
        if var loaded = store.sampleRecords.listed(in: store.v2SampleDirectoryURL(root, sampleUID: uid)) {
            loaded.substrateDisplay = substrate
            loaded.substrateRaw = substrate
            loaded.substrateTokens = [substrate]
            try store.writeSampleChecked(loaded, to: store.v2SampleDirectoryURL(root, sampleUID: uid))
        }
        return uid
    }

    @Test("tool compare aligns multiple samples by growth parameter and reports leftOut reasons")
    func compareGrowthVariableAcrossSamples() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        let store = LibraryStore()
        let root = lab.world.e.root
        let uidA = lab.world.e.s.uidA
        let sampleA = try #require(lab.world.e.service.activeSample(uidA, rootURL: root))
        let uidB = try addSample(batchID: "PN2", substrate: sampleA.substrateDisplay, root: root, store: store)
        let uidOtherSub = try addSample(batchID: "PN3", substrate: "STO(111)", root: root, store: store)
        let uidMissing = try addSample(batchID: "PN4", substrate: sampleA.substrateDisplay, root: root, store: store)

        try addGrowth(uidA, batchID: sampleA.batchId, fields: [.init("frontEnergy", "1.5")], root: root, store: store)
        try addGrowth(uidB, batchID: "PN2", fields: [.init("frontEnergy", "2.5")], root: root, store: store)
        try addGrowth(uidOtherSub, batchID: "PN3", fields: [.init("frontEnergy", "3.5")], root: root, store: store)

        typealias T = ThreeOmegaReadOnlyAnalysisTests
        _ = try lab.measure(0, factor: 1.0, salt: 10, temperature: "30")
        _ = try T().add(lab.world.e, device: "0deg", csv: ScreeningRunTests.thirdScaled(T.csv(salt: 11, temperature: "30"), by: 2.0), temperature: "30", sampleUID: uidB)
        _ = try T().add(lab.world.e, device: "0deg", csv: ScreeningRunTests.thirdScaled(T.csv(salt: 12, temperature: "30"), by: 3.0), temperature: "30", sampleUID: uidOtherSub)
        _ = try T().add(lab.world.e, device: "0deg", csv: ScreeningRunTests.thirdScaled(T.csv(salt: 13, temperature: "30"), by: 4.0), temperature: "30", sampleUID: uidMissing)

        let (answer, exitCode) = try ask(lab, ["--sample", "\(uidA),\(uidB),\(uidOtherSub),\(uidMissing)", "--by", "frontEnergy", "--harmonic", "3"], of: "compare")
        #expect(exitCode == 0)
        #expect(answer.results.count == 1)
        let res = try #require(answer.results.first)
        #expect(res.id.hasPrefix("com-"))
        #expect(Set(res.sampleUIDs ?? []) == Set([uidA, uidB]))
        #expect(res.summary.first?.contains("increasing") == true)
        #expect(answer.leftOut.contains { $0.sampleUID == uidOtherSub && $0.reason.contains("2") })
        #expect(answer.leftOut.contains { $0.sampleUID == uidMissing && $0.reason.contains("missing growth parameter") })
    }

    @Test("A comparison has the same id whichever other Samples were chosen with its own, so it can be published")
    func comparisonStandsAlone() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        typealias T = ThreeOmegaReadOnlyAnalysisTests
        let store = LibraryStore(), root = lab.world.e.root, a = lab.world.e.s.uidA
        let first = try #require(lab.world.e.service.activeSample(a, rootURL: root)), same = first.substrateDisplay
        let b = try addSample(batchID: "PN2", substrate: same, root: root, store: store)
        let withoutThird = try addSample(batchID: "PN3", substrate: same, root: root, store: store)
        let otherSubstrate = try addSample(batchID: "PN4", substrate: "STO(111)", root: root, store: store)
        let unknownGrowth = try addSample(batchID: "PN5", substrate: same, root: root, store: store)
        for (uid, batch, energy) in [(a, first.batchId, "1.5"), (b, "PN2", "2.5"), (withoutThird, "PN3", "3"), (otherSubstrate, "PN4", "3.5")] {
            try addGrowth(uid, batchID: batch, fields: [.init("frontEnergy", energy)], root: root, store: store)
        }
        var salt = 0
        func measure(_ uid: String, _ temperature: String, device: String = "0deg", instruments: Set<String> = ["8", "9", "10"], frequency: Double = 317.3, current: Double = 2) throws {
            salt += 1
            let csv = T.csv(instruments: instruments, salt: salt, temperature: temperature, current: current, scale: 1 + Double(salt) / 10)
            _ = try T().add(lab.world.e, device: device, csv: ThreeOmegaAnalysisFactsTests.edit(csv, set: ["6221_frequency_hz": { _ in frequency }]), temperature: temperature, sampleUID: uid)
        }
        // All within the tolerances of one condition, and only the first two are in the comparison of 3ω at 30 K.
        try measure(a, "30.01"); try measure(b, "30.03", frequency: 317.2)
        try measure(withoutThird, "30.2", instruments: ["8", "9"], frequency: 316, current: 1.99)
        try measure(otherSubstrate, "30.3", frequency: 315, current: 1.98)
        try measure(unknownGrowth, "30.35", frequency: 314, current: 1.97)
        try measure(unknownGrowth, "30.4", device: "30deg", frequency: 314, current: 1.97)
        // At 60 K the third Sample takes part with 3ω too.
        try measure(a, "60.01"); try measure(b, "60.02"); try measure(withoutThird, "60.2", frequency: 316, current: 1.99)

        func compare(_ uids: [String], _ words: [String] = []) throws -> [AnalysisOfSamples.Result] {
            try ask(lab, ["--sample", uids.joined(separator: ","), "--by", "frontEnergy"] + words, of: "compare").answer.results
        }
        let all = try compare([a, b, withoutThird, otherSubstrate, unknownGrowth])
        #expect(all.count == 6, "\(all.map(\.conditions))")
        let third = try #require(all.first { $0.conditions.contains("harmonic 3") && Set($0.sampleUIDs ?? []) == [a, b] })
        #expect(third.conditions.suffix(3) == ["temperature 30.02 K", "current 0.002 A", "frequency 317.2 Hz"], "\(third.conditions)")
        for result in all {
            let own = try compare(result.sampleUIDs ?? [])
            #expect(own.contains { $0.id == result.id }, "\(result.conditions) against \(own.map(\.conditions))")
        }
        #expect(try Set(compare([a, b, withoutThird, otherSubstrate, unknownGrowth], ["--harmonic", "3", "--temperature", "30"]).map(\.id)) == [third.id])

        let saved = try lab.save(all.map(\.id))
        #expect(saved.problems.isEmpty, "\(saved.problems)")
        #expect(try lab.world.update(saved).toolResults?.map(\.id) == all.map(\.id))
    }

    @Test("tool compare works across temperatures and recomputes by result id")
    func compareTemperatureAndRecomputeByID() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        _ = try lab.measure(0, factor: 1.0, salt: 1, temperature: "30")
        _ = try lab.measure(0, factor: 1.8, salt: 2, temperature: "60")

        let (answer, exitCode) = try ask(lab, ["--sample", lab.world.e.s.uidA, "--by", "temperature", "--harmonic", "3"], of: "compare")
        #expect(exitCode == 0)
        let res = try #require(answer.results.first)
        #expect(res.id.hasPrefix("com-"))
        #expect(res.summary.first?.contains("increasing") == true)
        let header = try #require(try lab.tools.load(res.id).report.table.csv.split(separator: "\n").first)
        #expect(header.hasPrefix("parameter_K,"))
        #expect(!header.contains("temperature_K"))

        var environment = InboxAgentCommandLine.Environment()
        environment.isolation = nil
        environment.toolResultsFolder = lab.tools.folder
        let again = try InboxAgentCommandLine.run(
            command: "tool",
            arguments: ["SpinLab", "--inbox-agent", "tool", "compare", "--result", res.id],
            environment: environment
        )
        #expect(again.exitCode == 0)
    }

    @Test("CLI validation for --by and retirement of analyze compare")
    func compareCLIValidation() throws {
        let lab = Lab(world: try .make()); defer { lab.world.cleanup() }
        _ = try lab.measure(0, factor: 1.0, salt: 1, temperature: "30")
        let uid = lab.world.e.s.uidA
        let file = lab.world.scratch.appending(path: "cmp.csv")
        try "parameter_mJ,value_ohm,sample\n1,2,A\n2,4,B\n".write(to: file, atomically: true, encoding: .utf8)

        #expect(throws: AppError.self) { try ask(lab, ["--sample", uid], of: "compare") }
        #expect(throws: AppError.self) { try ask(lab, ["--sample", uid, "--by", "frontEnergy"], of: "symmetry") }
        #expect(throws: AppError.self) { try ask(lab, ["--sample", uid, "--by", "temperature", "--temperature", "30"], of: "compare") }
        #expect(throws: AppError.self) {
            var environment = InboxAgentCommandLine.Environment()
            environment.isolation = nil
            environment.toolResultsFolder = lab.tools.folder
            _ = try InboxAgentCommandLine.run(
                command: "tool",
                arguments: ["SpinLab", "--inbox-agent", "tool", "compare", "--in", file.path, "--by", "frontEnergy"],
                environment: environment
            )
        }
        #expect(throws: AppError.self) {
            var environment = InboxAgentCommandLine.Environment()
            environment.isolation = nil
            environment.toolResultsFolder = lab.tools.folder
            _ = try InboxAgentCommandLine.run(
                command: "analyze",
                arguments: ["SpinLab", "--inbox-agent", "analyze", "compare", "--help"],
                environment: environment
            )
        }
    }
}
