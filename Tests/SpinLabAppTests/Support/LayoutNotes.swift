import AppKit
import Testing
import TestFilesBoundary

/// What the record of a failed layout test needs (scripts/test_failure_record.py): text fields that macOS gave another
/// height than they ask for, a change of screen or scroll bars, and whether a layout still moved after the test measured
/// it. Does nothing unless scripts/swift_test_watchdog.py asked for notes.
@MainActor
enum LayoutNotes {
    /// The views a test measured, held until it ends, so that a failure can look at them again. See `.layoutNotes`.
    @TaskLocal static var watch: Watch?
    private static var screen = ""

    /// Call right where a test reads the layout. `parts` are the named frames it compares, when it has any.
    static func measured(_ view: NSView, _ name: String, parts: (@MainActor () -> [String: CGRect])? = nil) {
        guard spinlab_test_notes_wanted() else { return }
        noteScreen()
        let watched = Watched(view: view, window: view.window, name: name, parts: parts)
        for field in misreadFields(in: view, parts: parts?() ?? [:]) {
            note("misread", "\(name), \(Int(view.bounds.width)) pt wide: \(field)")
        }
        if let watch, !watch.views.contains(where: { $0.view === view }) { watch.views.append(watched) }
    }

    static func note(_ kind: String, _ text: String) {
        guard spinlab_test_notes_wanted() else { return }
        let oneLine = text.split(whereSeparator: { $0.isNewline || $0 == "\t" }).joined(separator: " ")
        spinlab_test_note(kind, Test.current?.sourceLocation.fileName ?? "-", oneLine)
    }

    /// Text fields laid out with another height than they ask for. macOS does so now and then, more often on a busy Mac: a
    /// 12 pt field gets the height of a 13 pt one or the other way round, and keeps it for the life of the view (#887).
    static func misreadFields(in view: NSView, parts: [String: CGRect] = [:]) -> [String] {
        var found: [String] = []
        func look(_ inner: NSView) {
            if let field = inner as? NSTextField, field.isEditable {
                let given = field.frame.height, asked = field.intrinsicContentSize.height
                if abs(given - asked) > 0.01 {
                    let centre = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: view)
                    let part = parts.filter { $0.value.contains(centre) }.min { $0.value.width * $0.value.height < $1.value.width * $1.value.height }?.key
                    found.append("a text field\(part.map { " in \($0)" } ?? "") is \(given) pt high but asks for \(asked) pt (font \(field.font?.pointSize ?? 0) pt)")
                }
            }
            inner.subviews.forEach(look)
        }
        look(view)
        return found
    }

    /// The parts that moved by more than half a point.
    static func moved(_ before: [String: CGRect], _ after: [String: CGRect]) -> String? {
        let changed = Set(before.keys).union(after.keys).filter { id in
            guard let a = before[id], let b = after[id] else { return true }
            return max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.width - b.width), abs(a.height - b.height)) > 0.5
        }.sorted()
        guard let first = changed.first else { return nil }
        func text(_ frame: CGRect?) -> String { frame.map { "\($0)" } ?? "not there" }
        return "\(changed.count) of \(max(before.count, after.count)) parts moved, first \(first): \(text(before[first])), then \(text(after[first]))"
    }

    private static func noteScreen() {
        let now = NSScreen.screens.map { "\(Int($0.frame.width))x\(Int($0.frame.height)) at \($0.backingScaleFactor)x" }.joined(separator: " + ")
            + (NSScroller.preferredScrollerStyle == .legacy ? ", scroll bars always shown" : ", scroll bars over the content")
        guard now != screen else { return }
        note(screen.isEmpty ? "screen" : "screen-changed", screen.isEmpty ? now : "from \(screen) to \(now)")
        screen = now
    }

    struct Watched {
        let view: NSView
        let window: NSWindow?
        let name: String
        let parts: (@MainActor () -> [String: CGRect])?

        @MainActor var frames: [String: CGRect] {
            if let parts { return parts() }
            var all = ["whole content": CGRect(origin: .zero, size: view.fittingSize)]
            func add(_ inner: NSView, _ path: String) {
                all[path] = inner.frame
                for (index, sub) in inner.subviews.enumerated() { add(sub, "\(path)/\(index) \(type(of: sub))".suffix(160).description) }
            }
            add(view, "view")
            return all
        }

        @MainActor var picture: Data? {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep.tiffRepresentation
        }
    }

    @MainActor
    final class Watch {
        var views: [Watched] = []
        private var failed = false

        /// At the first failure of a test: gives the layout 0.2 s more and says whether anything still moves.
        func look() {
            guard !failed else { return }
            failed = true
            let before = views.map { ($0.frames, $0.picture) }
            for _ in 0..<10 {
                views.forEach { $0.view.layoutSubtreeIfNeeded() }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            compare(before)
        }

        /// Once more after a failed test has ended: work handed to the main thread cannot run before that.
        func lookAgain() async {
            guard failed, !views.isEmpty else { return }
            let before = views.map { ($0.frames, $0.picture) }
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(20))
                views.forEach { $0.view.layoutSubtreeIfNeeded() }
            }
            compare(before)
        }

        private func compare(_ before: [(frames: [String: CGRect], picture: Data?)]) {
            for (watched, old) in zip(views, before) {
                if let moved = LayoutNotes.moved(old.frames, watched.frames) {
                    note("moved", "\(watched.name): \(moved)")
                } else if old.picture != watched.picture {
                    note("redrawn", "\(watched.name): every part stayed in place but the picture changed")
                }
            }
            note("looked", "\(views.count)")
        }
    }
}

/// Looks at the views of a layout test again at the moment it fails.
struct LayoutNotesTrait: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        guard testCase != nil, spinlab_test_notes_wanted() else { return try await function() }
        let watch = await LayoutNotes.Watch()
        let onFailure: IssueHandlingTrait = .compactMapIssues { issue in
            if Thread.isMainThread { MainActor.assumeIsolated { watch.look() } }
            return issue
        }
        try await LayoutNotes.$watch.withValue(watch) {
            try await onFailure.provideScope(for: test, testCase: testCase) {
                do { try await function() } catch {
                    await watch.lookAgain()
                    throw error
                }
                await watch.lookAgain()
            }
        }
    }
}

extension Trait where Self == LayoutNotesTrait {
    static var layoutNotes: Self { Self() }
}
