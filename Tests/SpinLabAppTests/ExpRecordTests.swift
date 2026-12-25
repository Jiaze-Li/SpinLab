import AppKit
import SwiftUI
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

enum ExpRecord {
    static func fillSharedQueue() {
        let seconds = Double(ProcessInfo.processInfo.environment["EXP_FILL"] ?? "0") ?? 0
        guard seconds > 0 else { return }
        for _ in 0..<300 { DispatchQueue.global().async { Thread.sleep(forTimeInterval: seconds) } }
        Thread.sleep(forTimeInterval: 1)
    }
}

@Suite("Exp old queue", .rulesGlobalState)
struct ExpOldQueueTests {
    typealias W = ResearchTopicSubmitTests.World
    @Test("Through the open app's write queue the same refusal holds (OLD)")
    func queueRefusesReplacedPicture() throws {
        ExpRecord.fillSharedQueue()
        let w = try W.make(); defer { w.cleanup() }
        #expect(w.lease.acquire(rootURL: w.e.root) == .writable)
        let (folder, set) = try ResearchFigureOriginTests.drawnFolder(w)
        try ResearchFigureOriginTests.otherPNG.write(to: folder.appending(path: try #require(set.figures.first).image))
        let requests = w.scratch.appending(path: "queue", directoryHint: .isDirectory)
        let done = DispatchSemaphore(value: 0)
        let box = ResearchFigureOriginTests.ResultBox()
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


}

@MainActor
@Suite("Exp late layout", .layoutNotes)
struct ExpLateTests {
    struct Late: View {
        @State var height: CGFloat = 40
        var body: some View {
            TextField("x", text: .constant("")).frame(width: 100)
                .padding(.top, height)
                .task { try? await Task.sleep(for: .milliseconds(120)); height = 80 }
        }
    }
    @Test("A page that grows after the test measured it")
    func late() {
        let hosting = NSHostingView(rootView: Late())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        for _ in 0..<3 { hosting.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        LayoutNotes.measured(hosting, "late page")
        #expect(hosting.fittingSize.height > 90)
    }
}
