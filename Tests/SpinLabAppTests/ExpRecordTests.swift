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
        let byTask: Bool
        @State var height: CGFloat = 40
        var body: some View {
            TextField("x", text: .constant("")).frame(width: 100)
                .padding(.top, height)
                .onAppear { if !byTask { Timer.scheduledTimer(withTimeInterval: 0.12, repeats: false) { _ in MainActor.assumeIsolated { height = 80 } } } }
                .task { if byTask { try? await Task.sleep(for: .milliseconds(20)); height = 80 } }
        }
    }
    @Test("A page that grows after the test measured it", arguments: [true, false])
    func late(byTask: Bool) {
        let hosting = NSHostingView(rootView: Late(byTask: byTask))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        for _ in 0..<3 { hosting.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        LayoutNotes.measured(hosting, byTask ? "grows by task" : "grows by timer")
        #expect(hosting.fittingSize.height > 90)
    }
}

@Suite("Exp tasks")
struct ExpTaskPoolTests {
    @Test("Other tests hold every thread of the Swift tasks")
    func pool() {
        for _ in 0..<24 { Task.detached(priority: .high) { Thread.sleep(forTimeInterval: 4) } }
        Thread.sleep(forTimeInterval: 3)
        #expect(Bool(false))
    }
}
