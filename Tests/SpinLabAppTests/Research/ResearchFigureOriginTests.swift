import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #693: a picture that SpinLab did not draw cannot be saved or published as a standard figure. Synthetic data, isolated Library.
@Suite("Research topics: figure origin", .rulesGlobalState)
struct ResearchFigureOriginTests {
    typealias W = ResearchTopicSubmitTests.World

    /// A second valid PNG (2×1 pixels), never drawn by SpinLab.
    static let otherPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAD0lEQVR4nGP4z8Dwn4EBAA/6Af8P+GB0AAAAAElFTkSuQmCC")!

    /// The figures of one Sample, drawn the way `topics submit` draws them.
    static func drawnFolder(_ w: W) throws -> (folder: URL, set: ResearchFigureSet) {
        let folder = w.scratch.appending(path: "drawn-\(UUID().uuidString)", directoryHint: .isDirectory)
        let selection = ThreeOmegaReadOnlyAnalysis.Selection(datasetIDs: [], sourceIDs: [], sampleUIDs: [w.e.s.uidA])
        let request = try ThreeOmegaStandardFigureRun.parseRequest(views: nil, with: nil, offset: nil)
        let service = ResearchTopicService(rootURL: w.e.root, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: w.lease)
        let drawn = try ResearchSubmitCommand.drawFigures(
            selection: selection, request: request, parameters: ["views": "default"], libraryRoot: w.e.root, service: service, into: folder
        )
        return (folder, drawn.set)
    }

    static func service(_ w: W) -> ResearchTopicService {
        ResearchTopicService(rootURL: w.e.root, assets: LibraryAssetService(libraryStore: LibraryStore()), lease: w.lease)
    }

    @Test("A same-named valid PNG put in place of a drawn figure, with its data, references and metadata kept, is not saved")
    func replacedPictureIsRefused() throws {
        let w = try W.make(); defer { w.cleanup() }
        #expect(w.lease.acquire(rootURL: w.e.root) == .writable)
        let (folder, set) = try Self.drawnFolder(w)
        let first = try #require(set.figures.first)
        try Self.otherPNG.write(to: folder.appending(path: first.image))
        let saved = try Self.service(w).save(draft: w.draft(), figuresFolder: folder, filling: ResearchEvidenceStandIn())
        #expect(saved.state == "refused", "\(saved)")
        #expect(saved.problems.contains { $0.contains(first.id) })
    }

    @Test("Replacing the data, the references or the metadata of a drawn figure is refused too; the untouched folder is saved with its origin")
    func otherChangesAreRefusedAndDrawnFiguresKeepTheirOrigin() throws {
        let w = try W.make(); defer { w.cleanup() }
        #expect(w.lease.acquire(rootURL: w.e.root) == .writable)
        let (folder, set) = try Self.drawnFolder(w)
        let first = try #require(set.figures.first)

        // The same picture and data, but another Dataset revision and caption in the description.
        var edited = set
        edited.figures[0].datasets = [.init(id: "ds_other", revision: 9)]
        edited.figures[0].caption = "Something else"
        try ResearchTopicStore.makeEncoder().encode(edited).write(to: folder.appending(path: "figures.json"))
        let refusedMetadata = try Self.service(w).save(draft: w.draft(), figuresFolder: folder, filling: ResearchEvidenceStandIn())
        #expect(refusedMetadata.state == "refused" && refusedMetadata.problems.contains { $0.contains(first.id) }, "\(refusedMetadata)")

        // The picture's data file replaced.
        try ResearchTopicStore.makeEncoder().encode(set).write(to: folder.appending(path: "figures.json"))
        let original = try Data(contentsOf: folder.appending(path: first.data))
        try Data(#"{"x":[0],"y":[0]}"#.utf8).write(to: folder.appending(path: first.data))
        #expect(try Self.service(w).save(draft: w.draft(), figuresFolder: folder, filling: ResearchEvidenceStandIn()).state == "refused")
        try original.write(to: folder.appending(path: first.data))

        // A figure that carries no origin at all (an outside picture) is refused with the plain reason.
        var bare = set
        bare.figures[0].origin = nil
        try ResearchTopicStore.makeEncoder().encode(bare).write(to: folder.appending(path: "figures.json"))
        let outside = try Self.service(w).save(draft: w.draft(), figuresFolder: folder, filling: ResearchEvidenceStandIn())
        #expect(outside.state == "refused" && outside.problems.contains { $0.contains("not drawn by SpinLab") })

        // The untouched folder is saved, and the stored figures lead back to Dataset, revision, method and parameters.
        try ResearchTopicStore.makeEncoder().encode(set).write(to: folder.appending(path: "figures.json"))
        let saved = try Self.service(w).save(draft: w.draft(), figuresFolder: folder, filling: ResearchEvidenceStandIn())
        #expect(saved.state == "saved", "\(saved)")
        let topicID = try #require(saved.topicID)
        let shown = try Self.service(w).show(topicID: topicID)
        let update = try #require(shown?.updates.first)
        #expect(!update.figures.isEmpty)
        for figure in update.figures {
            let origin = try #require(figure.origin)
            #expect(origin.source == "spinlab" && origin.tool == "topics submit" && origin.parameters["kind"] == figure.kind.rawValue)
            #expect(!figure.datasets.isEmpty && figure.datasets.allSatisfy { ($0.revision ?? 0) >= 1 })
            #expect(origin.imageSHA256.count == 64 && origin.dataSHA256.count == 64 && origin.seal.count == 64)
        }
        #expect(try Self.service(w).figureProblems(of: [update]).isEmpty)

        // Publishing looks again: a stored picture replaced afterwards is reported.
        let stored = w.e.root.appending(path: "records/research/\(update.topicID)/updates/\(update.id)/\(update.figures[0].image)")
        try Self.otherPNG.write(to: stored)
        #expect(try Self.service(w).figureProblems(of: [update]).first?.contains(update.figures[0].id) == true)
    }

    @Test("Through the open app's write queue the same refusal holds")
    func queueRefusesReplacedPicture() throws {
        let w = try W.make(); defer { w.cleanup() }
        #expect(w.lease.acquire(rootURL: w.e.root) == .writable)
        let (folder, set) = try Self.drawnFolder(w)
        try Self.otherPNG.write(to: folder.appending(path: try #require(set.figures.first).image))
        let requests = w.scratch.appending(path: "queue", directoryHint: .isDirectory)
        if ProcessInfo.processInfo.environment["SATURATE"] == "1" { for _ in 0..<200 { DispatchQueue.global().async { Thread.sleep(forTimeInterval: 8) } } }
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        DispatchQueue.global().async {
            box.value = try? ResearchTopicSaveQueue.submitAndWait(
                draft: w.draft(), figuresFolder: folder, libraryRoot: w.e.root, requestsDirectory: requests, timeout: 5, processingLimit: 30
            )
            done.signal()
        }
        var handled = false
        for _ in 0..<100 where !handled {
            handled = ResearchTopicSaveQueue.processNext(
                requestsDirectory: requests, lease: w.lease, assets: LibraryAssetService(libraryStore: LibraryStore()), filling: ResearchEvidenceStandIn()
            )
            if !handled { Thread.sleep(forTimeInterval: 0.05) }
        }
        #expect(done.wait(timeout: .now() + 20) == .success)
        #expect(handled && box.value?.state == "refused", "\(String(describing: box.value))")
    }

    @Test("Through the open app's write queue the same refusal holds (NEWFIX)")
    func queueRefusesReplacedPictureNew() throws {
        let w = try W.make(); defer { w.cleanup() }
        #expect(w.lease.acquire(rootURL: w.e.root) == .writable)
        let (folder, set) = try Self.drawnFolder(w)
        try Self.otherPNG.write(to: folder.appending(path: try #require(set.figures.first).image))
        let requests = w.scratch.appending(path: "queue", directoryHint: .isDirectory)
        if ProcessInfo.processInfo.environment["SATURATE"] == "1" { for _ in 0..<200 { DispatchQueue.global().async { Thread.sleep(forTimeInterval: 8) } } }
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        Thread {
            box.value = try? ResearchTopicSaveQueue.submitAndWait(
                draft: w.draft(), figuresFolder: folder, libraryRoot: w.e.root, requestsDirectory: requests, timeout: 60, processingLimit: 60
            )
            done.signal()
        }.start()
        var handled = false
        while done.wait(timeout: .now() + 0.02) == .timedOut {
            handled = ResearchTopicSaveQueue.processNext(
                requestsDirectory: requests, lease: w.lease, assets: LibraryAssetService(libraryStore: LibraryStore()), filling: ResearchEvidenceStandIn()
            ) || handled
        }
        #expect(handled && box.value?.state == "refused", "\(String(describing: box.value))")
    }

    final class ResultBox: @unchecked Sendable { var value: ResearchSaveResult? }

    @Test("An update saved before origins existed is read as before")
    func oldUpdatesStayReadable() throws {
        let old = #"{"id":"f","kind":"loopOverlay","view":"raw","datasets":[],"image":"a.png","data":"a.json","featured":false}"#
        let figure = try JSONDecoder().decode(ResearchFigure.self, from: Data(old.utf8))
        #expect(figure.origin == nil)
        #expect(!String(decoding: try ResearchTopicStore.makeEncoder().encode(figure), as: UTF8.self).contains("origin"))
    }

    @Test("Evidence that matched no figure is listed with why; a missing capability and a retryable failure differ")
    func unmatchedEvidenceAndFailureKinds() {
        func item(_ id: String, temperature: Double?, harmonic: Int? = 3, figures: [String] = []) -> ResearchEvidence {
            ResearchEvidence(id: id, sampleUID: "s", sample: nil, device: "30deg", harmonic: harmonic, temperatureK: temperature, currentRmsA: nil, frequencyHz: nil,
                             datasets: [], quantity: nil, method: nil, value: nil, unit: nil, figures: figures)
        }
        let rows = ResearchSubmitCommand.withoutFigure([item("e1", temperature: 30), item("e2", temperature: nil, harmonic: nil), item("e3", temperature: 30, figures: ["fig"])])
        #expect(rows.map(\.evidenceID) == ["e1", "e2"])
        #expect(rows[0].reason.contains("matched") && rows[1].reason.contains("no harmonic"))

        var retry = ResearchSubmitResult(state: "savedLocally", step: "publish")
        retry.retryable = true
        #expect(retry.exitCode == 1)
        var missing = ResearchSubmitResult(state: "savedLocally", step: "publish")
        missing.missing = "the publish helper script"
        #expect(missing.exitCode == 4)
        var refused = ResearchSubmitResult(state: "savedLocally", step: "publish")
        refused.retryable = false
        #expect(refused.exitCode == 4)
    }
}
