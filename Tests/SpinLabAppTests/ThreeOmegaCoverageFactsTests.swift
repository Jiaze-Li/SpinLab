import Foundation
import SwiftUI
import AppKit
import Testing
import SpinLabDomain
@testable import SpinLabApp

/// 3ω coverage facts on synthetic Datasets: what is measured, what is shared, and the hints with their basis.
@Suite("3ω coverage facts")
struct ThreeOmegaCoverageFactsTests {
    private func m(
        _ sample: String, _ device: String?, _ kelvin: Double?, batch: String = "B1", kind: ThreeOmegaCoverageMeasurement.Kind = .fieldSweep,
        current: Double? = 1.0, frequency: Double? = 317, at: Double? = nil, geometry: SampleDeviceGeometry? = nil, id: String = UUID().uuidString
    ) -> ThreeOmegaCoverageMeasurement {
        ThreeOmegaCoverageMeasurement(
            datasetID: id, sampleKey: sample, sampleName: sample, batchID: batch, kind: kind,
            devices: device.map { [$0] } ?? [], temperatureK: kelvin, excitationCurrentRmsMA: current, excitationFrequencyHz: frequency,
            measuredAt: at.map { Date(timeIntervalSince1970: $0) }, geometry: geometry
        )
    }

    private func facts(_ items: [ThreeOmegaCoverageMeasurement], _ sample: String = "S1") -> ThreeOmegaCoverageFacts? {
        ThreeOmegaCoverage.facts(for: items).first { $0.sampleKey == sample }
    }

    private func excitationLine(_ facts: ThreeOmegaCoverageFacts) throws -> String {
        let lines = ThreeOmegaCoverageText(facts).facts
        return try #require(lines.first { $0.title == "Excitation" }).text
    }

    @Test("angles and temperatures measured, ordered by angle then temperature")
    func coverageGrid() throws {
        let f = try #require(facts([m("S1", "30deg", 90), m("S1", "0deg", 70), m("S1", "0deg", 50), m("S1", "30deg", 70)]))
        #expect(f.devices.map(\.label) == ["0deg", "30deg"])
        #expect(f.devices[0].temperatures.map(\.kelvin) == [50, 70])
        #expect(f.devices[1].temperatures.map(\.kelvin) == [70, 90])
        #expect(f.fieldSweepCount == 4)
    }

    @Test("a temperature shared by devices names them; a temperature of one device is not shared")
    func sharedTemperatures() throws {
        let f = try #require(facts([m("S1", "0deg", 50), m("S1", "0deg", 70), m("S1", "30deg", 70.2), m("S1", "60deg", 70)]))
        #expect(f.sharedTemperatures.count == 1 && abs(f.sharedTemperatures[0].kelvin - 70) < 0.2)
        #expect(f.sharedTemperatures[0].devices == ["0deg", "30deg", "60deg"])
    }

    @Test("repeats are counted per device and temperature")
    func repeats() throws {
        let f = try #require(facts([m("S1", "0deg", 70), m("S1", "0deg", 70.05), m("S1", "0deg", 50), m("S1", "30deg", 70)]))
        #expect(f.repeats == [.init(device: "0deg", kelvin: 70, count: 2)])
    }

    @Test("current and frequency: one group when they match, several (with devices) when they differ")
    func excitationConsistency() throws {
        let same = try #require(facts([m("S1", "0deg", 70, frequency: 317.3), m("S1", "30deg", 70, frequency: 317.3)]))
        #expect(same.excitation.currentGroups.count == 1 && same.excitation.frequencyGroups.count == 1)
        #expect(try excitationLine(same) == "current 1 mA rms on every device · frequency 317.3 Hz on every device")
        let differ = try #require(facts([m("S1", "0deg", 70, current: 1), m("S1", "30deg", 70, current: 2), m("S1", "60deg", 70, current: 2, frequency: 13)]))
        #expect(differ.excitation.currentGroups.count == 2)
        #expect(differ.excitation.currentGroups.map(\.devices) == [["0deg"], ["30deg", "60deg"]])
        #expect(differ.excitation.frequencyGroups.count == 2)
        let line = try excitationLine(differ)
        #expect(line.contains("current differs") && line.contains("frequency differs"))
        #expect(!line.contains("unknown"))
    }

    @Test("an unread current or frequency is counted, not reported as a mismatch")
    func unrecordedExcitation() throws {
        let f = try #require(facts([m("S1", "0deg", 70, current: nil, frequency: nil), m("S1", "30deg", 70)]))
        #expect(f.excitation.currentGroups.count == 1 && f.excitation.frequencyGroups.count == 1)
        #expect(f.excitation.notRecordedCount == 1)
        let line = try excitationLine(f)
        #expect(!line.contains("every device") && !line.contains("differs"))
        #expect(line.contains("1 dataset with unknown values"))
    }

    @Test("partial frequency coverage names the known device and leaves current independent")
    func partialFrequency() throws {
        for (known, unknown) in [("0deg", "30deg"), ("30deg", "0deg")] {
            let f = try #require(facts([m("S1", known, 70, frequency: 17), m("S1", unknown, 70, frequency: nil)]))
            let line = try excitationLine(f)
            #expect(line.contains("current 1 mA rms on every device"))
            #expect(line.contains("frequency 17 Hz (\(known)), unknown (\(unknown))"))
            #expect(!line.contains("file(s) not read"))
        }
    }

    @Test("a known repeat does not fill in its device's unknown current")
    func partialCurrentOnRepeat() throws {
        let f = try #require(facts([m("S1", "0deg", 70), m("S1", "0deg", 70, current: nil)]))
        let line = try excitationLine(f)
        #expect(line.contains("current 1 mA rms (0deg), unknown (0deg)"))
        #expect(line.contains("frequency 317 Hz on every device"))
    }

    @Test("unknown values neither hide measured differences nor imply a mismatch by themselves")
    func unknownAndDifferentExcitations() throws {
        let a = m("S1", "0deg", 70, current: nil, frequency: nil)
        let empty = try #require(facts([a]))
        #expect(try excitationLine(empty).hasPrefix("current unknown · frequency unknown"))
        let mixed = try #require(facts([a, m("S1", "30deg", 70, frequency: 17), m("S1", "60deg", 70, frequency: 317.3)]))
        let line = try excitationLine(mixed)
        #expect(line.contains("frequency differs") && line.contains("17 Hz (30deg)"))
        #expect(line.contains("317.3 Hz (60deg), unknown (0deg)"))
    }

    @Test("last measured date is the latest recorded one; none recorded gives nil")
    func lastDate() throws {
        let f = try #require(facts([m("S1", "0deg", 70, at: 100), m("S1", "0deg", 50, at: 300), m("S1", "30deg", 70)]))
        #expect(f.lastMeasuredAt == Date(timeIntervalSince1970: 300))
        #expect(try #require(facts([m("S1", "0deg", 70)])).lastMeasuredAt == nil)
    }

    @Test("RT and geometry are plain information: absence is not an error")
    func rtAndGeometry() throws {
        let none = try #require(facts([m("S1", "0deg", 70)]))
        #expect(none.resistance.datasetCount == 0)
        #expect(none.geometry.complete.isEmpty && none.geometry.incomplete == ["0deg"])
        var table = SampleDeviceGeometry()
        table.defaults = .init(lxxUm: 100, lxyUm: 20, thicknessNm: 5)
        table.devices = [.init(angleDeg: 0, number: nil, lxxUm: nil, lxyUm: nil, thicknessNm: nil)]
        let have = try #require(facts([
            m("S1", "0deg", 70, geometry: table), m("S1", "30deg", 70, geometry: table), m("S1", nil, nil, kind: .rt, id: "rt1"),
        ]))
        #expect(have.resistance.datasetCount == 1)
        #expect(have.geometry.complete == ["0deg"] && have.geometry.incomplete == ["30deg"])
    }

    @Test("Datasets without a device or temperature are counted, never placed")
    func unplaced() throws {
        let f = try #require(facts([m("S1", "0deg", 70), m("S1", nil, 70), m("S1", "30deg", nil, frequency: nil)]))
        #expect(f.unplacedCount == 2)
        #expect(f.devices.count == 1 && f.devices[0].temperatures.count == 1)
        let line = try excitationLine(f)
        #expect(line.contains("frequency 317 Hz (0deg)") && !line.contains("every device"))
    }

    @Test("a Sample without any 3ω field sweep has no facts (RT alone does not make one)")
    func onlyThreeOmegaSamples() {
        let all = ThreeOmegaCoverage.facts(for: [m("S1", "0deg", 70, kind: .rt), m("S2", "0deg", 70)])
        #expect(all.map(\.sampleKey) == ["S2"])
    }

    @Test("hint: a device lacking temperatures that other devices have, with those devices as basis")
    func sameTemperatureHint() throws {
        let f = try #require(facts([
            m("S1", "0deg", 50), m("S1", "0deg", 70), m("S1", "30deg", 50), m("S1", "30deg", 70), m("S1", "60deg", 70),
        ]))
        let hint = try #require(f.hints.first { $0.device == "60deg" })
        #expect(hint.kind == .sameTemperatureAsOtherDevices)
        #expect(hint.temperaturesK == [50])
        #expect(hint.basis == ["0deg", "30deg"])
        #expect(f.hints.allSatisfy { $0.device != "0deg" && $0.device != "30deg" })
    }

    @Test("hint temperatures come from the data: other temperatures give other hints, none are fixed")
    func noFixedProtocol() throws {
        let f = try #require(facts([m("S1", "0deg", 12), m("S1", "0deg", 33), m("S1", "30deg", 33)]))
        let hint = try #require(f.hints.first)
        #expect(hint.device == "30deg" && hint.temperaturesK == [12] && hint.basis == ["0deg"])
        let alone = try #require(facts([m("S1", "0deg", 50), m("S1", "0deg", 70), m("S1", "0deg", 90)]))
        #expect(alone.hints.isEmpty)
    }

    @Test("batch hint: the same device of another Sample of the Batch was measured at temperatures this one lacks")
    func batchHint() throws {
        let items = [
            m("S1", "0deg", 70), m("S2", "0deg", 70), m("S2", "0deg", 40), m("S2", "30deg", 25), m("S3", "0deg", 10, batch: "B2"),
        ]
        let f = try #require(facts(items))
        let hint = try #require(f.hints.first { $0.kind == .sameDeviceInBatch })
        #expect(hint.device == "0deg" && hint.temperaturesK == [40] && hint.basis == ["S2"])
        #expect(f.hints.filter { $0.kind == .sameDeviceInBatch }.count == 1)
    }

    @Test("wording states the basis, names no protocol and never calls a gap a problem")
    func wording() throws {
        let f = try #require(facts([m("S1", "0deg", 50), m("S1", "30deg", 50), m("S1", "60deg", 70)]))
        let text = ThreeOmegaCoverageText(f)
        #expect(text.hints.contains { $0.contains("60deg") && $0.contains("0deg, 30deg") && $0.contains("50 K") })
        let all = (text.facts.map { $0.title + $0.text } + text.hints).joined(separator: " ").lowercased()
        for word in ["missing", "incomplete", "warning", "error", "should", "must", "required"] { #expect(!all.contains(word)) }
        #expect(text.facts.first { $0.title == "For α/β" }?.text.contains("RT: none in the Library") == true)
    }
}

/// How catalog rows become coverage input: confirmed facts only, per-channel devices, RT kept apart.
@Suite("3ω coverage loader")
struct ThreeOmegaCoverageLoaderTests {
    private func entry(
        _ id: String, workflow: String?, origin: ContextOrigin = .manual, conditions: [String: ContextConditionValue] = [:],
        channels: [EffectiveChannel]? = nil, sample: String = "S1"
    ) -> MeasurementCatalogEntry {
        MeasurementCatalogEntry(
            datasetID: id, datasetFormat: MeasurementTableCodec.format, revision: 1, sourceID: "src-\(id)", sampleUID: "uid-\(sample)",
            originalFileName: "\(id).lvm", workflowID: workflow, workflowOrigin: origin, conditions: conditions,
            effectiveChannels: channels, datasetChannelIDs: [], measuredAt: "2026-01-02T03:04:05Z", measuredAtOrigin: .rule,
            sampleDisplayName: sample, batchID: "B1", substrate: "", sampleNumericTags: [:], sampleKey: sample
        )
    }

    private func value(_ text: String, _ origin: ContextOrigin = .rule) -> ContextConditionValue { .init(value: text, origin: origin) }

    private func measurements(_ entries: [MeasurementCatalogEntry]) -> [ThreeOmegaCoverageMeasurement] {
        ThreeOmegaCoverageLoader.measurements(in: MeasurementCatalog(datasets: entries, sourceOnly: [])) { _ in (1.5, 317) }
    }

    @Test("a 3ω Dataset takes device, temperature and time from its confirmed context")
    func readsConfirmedContext() throws {
        let list = measurements([entry("a", workflow: "3w", conditions: ["device": value("30deg"), "temperature": value("70 K")])])
        let m = try #require(list.first)
        #expect(m.kind == .fieldSweep && m.devices == ["30deg"] && m.temperatureK == 70)
        #expect(m.excitationCurrentRmsMA == 1.5 && m.excitationFrequencyHz == 317 && m.measuredAt != nil)
    }

    @Test("an unconfirmed condition is not used, and an unconfirmed workflow is not 3ω")
    func ignoresUnconfirmed() throws {
        let list = measurements([
            entry("a", workflow: "3w", conditions: ["device": value("0deg", .unknown), "temperature": value("70", .unknown)]),
            entry("b", workflow: "3w", origin: .unknown, conditions: ["device": value("0deg")]),
        ])
        let kept = try #require(list.first)
        // The confirmed-workflow Dataset stays but names no device or temperature; the other is not 3ω at all.
        #expect(list.count == 1)
        #expect(kept.datasetID == "a" && kept.devices.isEmpty && kept.temperatureK == nil)
    }

    @Test("the device of a per-channel Dataset comes from its channels; RT is kept as RT and not read for excitation")
    func channelsAndRT() throws {
        let list = measurements([
            entry("a", workflow: "3w", conditions: ["temperature": value("50")], channels: [EffectiveChannel(id: "c1", device: "60deg")]),
            entry("r", workflow: "RT", conditions: ["device": value("0deg")]),
            entry("x", workflow: "afm"),
        ])
        #expect(list.count == 2)
        #expect(list.first { $0.datasetID == "a" }?.devices == ["60deg"])
        let rt = try #require(list.first { $0.datasetID == "r" })
        #expect(rt.kind == .rt && rt.excitationCurrentRmsMA == nil)
    }
}

/// The overview block renders the facts and the options headlessly (the screenshot is written when a folder is given).
@Suite("3ω coverage view")
@MainActor
struct ThreeOmegaCoverageViewRenderTests {
    @Test("an expanded block renders with facts and hints; SPINLAB_COVERAGE_SHOT_DIR keeps the picture")
    func rendersExpandedBlock() throws {
        func m(_ sample: String, _ device: String, _ kelvin: Double, current: Double = 1) -> ThreeOmegaCoverageMeasurement {
            ThreeOmegaCoverageMeasurement(
                datasetID: UUID().uuidString, sampleKey: sample, sampleName: sample, batchID: "PN99", kind: .fieldSweep, devices: [device],
                temperatureK: kelvin, excitationCurrentRmsMA: current, excitationFrequencyHz: 317,
                measuredAt: Date(timeIntervalSince1970: 1_770_000_000), geometry: nil
            )
        }
        let facts = try #require(ThreeOmegaCoverage.facts(for: [
            m("PN99-A", "0deg", 50), m("PN99-A", "0deg", 70), m("PN99-A", "0deg", 70), m("PN99-A", "30deg", 70), m("PN99-A", "30deg", 90),
            m("PN99-A", "60deg", 70, current: 2), m("PN99-B", "0deg", 30),
        ]).first)
        let view = WorkbenchThreeOmegaCoverageView(coverage: facts, startsExpanded: true)
            .padding(AppSpacing.md).frame(width: 760).background(Color.white).environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #expect(image.height > 200)
        if let folder = ProcessInfo.processInfo.environment["SPINLAB_COVERAGE_SHOT_DIR"] {
            let rep = NSBitmapImageRep(cgImage: image)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appending(path: "coverage-overview.png"))
        }
    }
}
