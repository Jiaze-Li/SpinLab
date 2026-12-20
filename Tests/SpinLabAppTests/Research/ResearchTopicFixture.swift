import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

/// The synthetic two-week Research Topic example (#666), built by test code in a temporary V2 Library, for later parts to
/// reuse. Twenty Samples with one Dataset each:
///
///   Week 1: Samples 1–10 measured at 30 K, 2 mA: R_AHE about +2 mΩ → claim c1 "positive", supported.
///   Week 2: Samples 11–20. 11–14, 16, 17 agree with c1; Sample 15 is the counterexample (−2 mΩ); Samples 18–20 were
///           measured at 5 mA, a condition mismatch, so they are not compared.
///   Second topic: another question that uses Sample 1's Dataset again, without copying it.
struct ResearchTopicFixture {
    let scenario: AssetTestSupport.Scenario
    let leaseDirectory: URL
    let lease: LibraryWriteLease
    let uids: [String]
    let datasetIDs: [String]

    var root: URL { scenario.root }

    static func make(samples count: Int = 20) throws -> ResearchTopicFixture {
        typealias T = AssetTestSupport
        let s = try T.makeScenario()
        var uids = [s.uidA, s.uidB]
        while uids.count < count {
            let sample = try T.makeSample(store: s.store, root: s.root, batch: "PN50\(1 + uids.count % 2)")
            uids.append(sample.sampleUID ?? sample.id)
        }
        var datasets: [String] = []
        for (index, uid) in uids.enumerated() {
            datasets.append(try T.ingest(s, file: try T.writeFixture(seed: Float(index)), target: uid).datasetIDs[0])
        }
        let leaseDirectory = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Research_lease_\(UUID().uuidString)", directoryHint: .isDirectory)
        let lease = LibraryWriteLease(lockDirectory: leaseDirectory)
        #expect(lease.acquire(rootURL: s.root) == .writable)
        return ResearchTopicFixture(scenario: s, leaseDirectory: leaseDirectory, lease: lease, uids: uids, datasetIDs: datasets)
    }

    func cleanup() {
        lease.release()
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: leaseDirectory)
    }

    func service(lease: LibraryWriteLease? = nil) -> ResearchTopicService {
        ResearchTopicService(rootURL: root, assets: scenario.service, lease: lease ?? self.lease)
    }

    // MARK: Drafts

    func evidence(_ n: Int, value: Double, current: Double = 0.002, revision: Int = 1) -> ResearchEvidence {
        ResearchEvidence(
            id: "e\(n)", sampleUID: uids[n - 1], sample: "Sample \(n)", device: "30deg", harmonic: 3, temperatureK: 30,
            currentRmsA: current, frequencyHz: 17, datasets: [.init(id: datasetIDs[n - 1], revision: revision)],
            quantity: "R_AHE", method: "HFE", value: value, unit: "Ω"
        )
    }

    func week1() -> ResearchDraft {
        ResearchDraft(
            topic: .init(id: nil, title: "AHE sign at 30 K", question: "Is the 3ω R_AHE of these films positive at 30 K and 2 mA?"),
            kind: .newMeasurement, title: "Week 1: Samples 1–10", summary: "All ten Samples give a positive R_AHE of about 2 mΩ.",
            author: .init(kind: "agent", name: "test-agent"),
            claims: [.init(
                id: "c1", text: "R_AHE is positive at 30 K, 2 mA.", state: .supported, change: .new,
                scope: "30 K, 2 mA, 17 Hz, 30deg device", limits: ["Samples 1–10 only"], evidence: (1...10).map { "e\($0)" }
            )],
            synthesis: .init(known: [.init(updateID: nil, claimID: "c1")], next: ["Measure Samples 11–20 under the same conditions."]),
            evidence: (1...10).map { evidence($0, value: 0.002) }
        )
    }

    /// A small follow-up on Samples 1–10 only (for Libraries built with fewer than 20 Samples).
    func followUp(topicID: String, firstUpdateID: String) -> ResearchDraft {
        ResearchDraft(
            topic: .init(id: topicID, title: nil, question: nil),
            kind: .recomputation, title: "Sample 1 again", summary: "Sample 1 read once more.",
            author: .init(kind: "agent", name: "test-agent"),
            claims: [.init(id: "c1", text: "Sample 1 still gives a positive R_AHE.", state: .supported, change: .supports,
                           against: [.init(updateID: firstUpdateID, claimID: "c1")], evidence: ["e1"])],
            synthesis: .init(known: [.init(updateID: nil, claimID: "c1")]),
            evidence: [evidence(1, value: 0.002)]
        )
    }

    func week2(topicID: String, firstUpdateID: String) -> ResearchDraft {
        let earlier = ResearchClaimRef(updateID: firstUpdateID, claimID: "c1")
        let agree = [11, 12, 13, 14, 16, 17]
        return ResearchDraft(
            topic: .init(id: topicID, title: nil, question: nil),
            kind: .newMeasurement, title: "Week 2: Samples 11–20",
            summary: "Six more Samples agree; Sample 15 has the opposite sign; Samples 18–20 were measured at 5 mA.",
            author: .init(kind: "agent", name: "test-agent"),
            claims: [
                .init(id: "c1", text: "Samples 11–14, 16, 17 also give a positive R_AHE.", state: .supported, change: .supports,
                      against: [earlier], scope: "30 K, 2 mA", evidence: agree.map { "e\($0)" }),
                .init(id: "c2", text: "Sample 15 has a negative R_AHE under the same conditions.", state: .conflicting, change: .revises,
                      against: [earlier], scope: "30 K, 2 mA", limits: ["one Sample"], counterEvidence: ["e15"], evidence: ["e15"]),
                .init(id: "c3", text: "Samples 18–20 cannot be compared: they were measured at 5 mA.", state: .uncertain, change: .new,
                      limits: ["different current"], evidence: ["e18", "e19", "e20"]),
            ],
            synthesis: .init(
                known: [earlier, .init(updateID: nil, claimID: "c1")],
                uncertain: [.init(updateID: nil, claimID: "c3")],
                conflicts: [.init(text: "Sample 15 disagrees with the rest.", claims: [.init(updateID: nil, claimID: "c2"), earlier])],
                next: ["Repeat Sample 15.", "Measure Samples 18–20 at 2 mA."]
            ),
            evidence: agree.map { evidence($0, value: 0.002) } + [evidence(15, value: -0.002)]
                + [18, 19, 20].map { evidence($0, value: 0.002, current: 0.005) }
        )
    }

    /// A second topic that uses Sample 1's Dataset again.
    func secondTopic() -> ResearchDraft {
        ResearchDraft(
            topic: .init(id: nil, title: "Sample 1 signal size", question: "How large is the 3ω signal of Sample 1?"),
            kind: .recomputation, title: "Sample 1 again", summary: "Sample 1's R_AHE re-read for its size.",
            author: .init(kind: "agent", name: "test-agent"),
            claims: [.init(id: "c1", text: "Sample 1 gives about 2 mΩ.", state: .supported, change: .new, evidence: ["e1"])],
            synthesis: .init(known: [.init(updateID: nil, claimID: "c1")]),
            evidence: [evidence(1, value: 0.002)]
        )
    }

    // MARK: Files

    /// Every Library file with its bytes, SQLite's transient side files left out; `skippingResearch` leaves out the topics.
    func snapshot(skippingResearch: Bool = false) throws -> [String: Data] {
        try Self.snapshot(of: root, skippingResearch: skippingResearch)
    }

    static func snapshot(of root: URL, skippingResearch: Bool = false) throws -> [String: Data] {
        var files: [String: Data] = [:]
        let rootPath = root.resolvingSymlinksInPath().path
        let walker = try #require(FileManager.default.enumerator(at: root.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in walker where !url.path.hasSuffix("-wal") && !url.path.hasSuffix("-shm") {
            let relative = String(url.resolvingSymlinksInPath().path.dropFirst(rootPath.count + 1))
            if skippingResearch, relative.hasPrefix("records/research") { continue }
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true { files[relative] = try Data(contentsOf: url) }
        }
        return files
    }

    /// Sample `n` (1-based) as the Library stores it.
    func sample(_ n: Int) throws -> LibrarySample {
        let url = scenario.store.v2SampleDirectoryURL(root, sampleUID: uids[n - 1]).appending(path: "sample.json")
        return try #require(scenario.store.decodeSample(from: url))
    }

    /// A prepared figure folder: `count` figures (a 1×1 PNG and a small curve file each) and one coverage row per figure.
    func figureFolder(sampleUID: String, datasetID: String, count: Int = 2) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SpinLab_Research_figs_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        var set = ResearchFigureSet()
        for index in 1...count {
            try png.write(to: folder.appending(path: "f\(index).png"))
            try Data(#"{"x":[0,1],"y":[0,\#(index)]}"#.utf8).write(to: folder.appending(path: "f\(index).json"))
            set.figures.append(.init(
                id: "fig_\(index)", kind: .loopOverlay, view: .raw, sampleUID: sampleUID, harmonic: 3, temperatureK: 30,
                datasets: [.init(id: datasetID, revision: 1)], unit: "Ω", caption: "Loop \(index)", image: "f\(index).png", data: "f\(index).json"
            ))
            set.coverage.append(.init(sampleUID: sampleUID, temperatureK: 30, harmonic: 3, device: "30deg", state: .drawn, figures: ["fig_\(index)"]))
        }
        set.inputs = .init(selected: 1, analyzed: 1, items: [.init(datasetID: datasetID, sampleUID: sampleUID, status: .analyzed)])
        // A folder as `topics submit` leaves it: every figure carries SpinLab's origin and seal.
        let key = try #require(try ResearchFigureSeal.key(at: ResearchFigureSeal.defaultKeyURL(), create: true))
        try ResearchFigureSeal.sign(&set, folder: folder, tool: "topics submit", parameters: ["views": "test"], key: key)
        try ResearchTopicStore.makeEncoder().encode(set).write(to: folder.appending(path: "figures.json"))
        return folder
    }
}
