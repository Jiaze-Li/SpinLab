import Foundation
import SwiftUI
import Testing
@testable import SpinLabApp
@testable import SpinLabCore
@testable import SpinLabDomain

/// #655: the Inbox page discards only stray logs through the agent CLI's scan, never imports them,
/// and trashes them only on confirmation and only when they still have the planned bytes. Synthetic folders only.
@Suite("Inbox page discards only stray logs", .serialized, .rulesGlobalState)
struct InboxPageDiscardTests {
    @MainActor
    @Test("the incomplete report grows to show the reason for each additional file")
    func rendersReasons() {
        func height(_ items: [String]) -> CGFloat {
            let view = InboxIncompleteFilesBox(items: items).frame(width: 360)
            return NSHostingView(rootView: view).fittingSize.height
        }
        let first = "input/empty.csv — Empty measurement (no data)"
        let single = height([first])
        let multiple = height([first, "another/scan.csv — loop 1 recorded 5 of 49 planned points"])
        #expect(single > 0 && multiple > single)
    }

    private static func tempFolder(_ tag: String) throws -> URL {
        try makeTestInputFolder("spinlab-page-discard-\(tag)")
    }

    private static func write(_ text: String, _ relative: String, in root: URL) throws {
        let url = root.appending(path: relative, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private static let empty = "BATCH/PN999_run/PPMS_20260102_0304"

    /// An empty PPMS run (full + slim CSV, log) holding a valid run, a stray log, and a valid run with its own log.
    private static func scenario() throws -> URL {
        let input = try tempFolder("input")
        try write("", "\(empty)/PN999_SRO110_0deg_123w.csv", in: input)
        try write("", "\(empty)/details/PN999_SRO110_0deg_123w_full.csv", in: input)
        try write("run log", "\(empty)/run.log", in: input)
        try write("t,v\n1,2\n", "\(empty)/nested/PN999_SRO110_90deg_123w.csv", in: input)
        try write("stray", "lonely/stray.log", in: input)
        try write("t,v\n3,4\n", "good/PN999_SRO110_60deg_123w.csv", in: input)
        try write("good log", "good/good.log", in: input)
        return input
    }

    private static let expected: Set<String> = ["lonely/stray.log"]

    private static func plan(_ input: URL, archiveRoots: [String: URL] = [:]) -> [InboxPageDiscardGroup] {
        let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
        return InboxPageDiscardPlanner().plan(
            folders: [input], supportedExtensions: pipeline.supportedFileExtensions,
            ignoredExtensions: pipeline.ignoredFileExtensions, archiveRoots: archiveRoots
        )
    }

    @Test("the page plans only the stray log, shows reasons, and keeps the valid runs")
    func plansDiscards() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.scenario()
            defer { try? FileManager.default.removeItem(at: input) }
            let groups = Self.plan(input)
            #expect(groups.count == 1)
            let files = groups.flatMap(\.files)
            #expect(Set(files.map(\.path)) == Self.expected)
            #expect(files.first { $0.path == "lonely/stray.log" }?.discard == "strayLog")
            #expect(files.first { $0.path == "\(Self.empty)/run.log" } == nil)
            #expect(files.allSatisfy { $0.sha256 != nil })
            // The valid run nested in the empty run's folder and the run with its log are not planned.
            #expect(groups[0].importPaths.contains(input.appending(path: "lonely/stray.log").standardizedFileURL.path))
            #expect(!groups[0].importPaths.contains(input.appending(path: "good/good.log").standardizedFileURL.path))
        }
    }

    @Test("the page and the agent CLI decide the same discards for the same folder")
    func parityWithAgentPreview() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.scenario()
            let library = try Self.tempFolder("library")
            defer { [input, library].forEach { try? FileManager.default.removeItem(at: $0) } }
            let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
            let service = InboxAgentPreviewService(
                importPipeline: pipeline,
                draftBuilder: InboxConfirmationDraftBuilder(
                    metadataExtension: pipeline.metadataExtension,
                    workflowDefinitions: WorkflowDefinitionStore().loadResult().definitions
                )
            )
            let plan = service.preview(.init(inputRoot: input, libraryRoot: nil, archiveRoot: nil, answers: nil, rulesBook: "seeded"))
            let cli = Dictionary(uniqueKeysWithValues: (plan.measurements.flatMap(\.files) + plan.otherFiles)
                .filter { $0.discard != nil }.map { ($0.path, $0.discard ?? "") })
            let page = Dictionary(uniqueKeysWithValues: Self.plan(input).flatMap(\.files).map { ($0.path, $0.discard ?? "") })
            #expect(!page.isEmpty)
            #expect(page == cli)
        }
    }

    @Test("an individual empty input is kept while a stray log is offered for removal")
    func individuallyDroppedFiles() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.scenario()
            defer { try? FileManager.default.removeItem(at: input) }
            let pipeline = WorkflowRegistry.shared.defaultBundle().importPipeline
            func plan(_ paths: [String]) -> [InboxPageDiscardGroup] {
                InboxPageDiscardPlanner().plan(
                    folders: paths.map { input.appending(path: $0, directoryHint: .notDirectory) },
                    supportedExtensions: pipeline.supportedFileExtensions,
                    ignoredExtensions: pipeline.ignoredFileExtensions, archiveRoots: [:]
                )
            }
            #expect(Set(plan(["lonely/stray.log"]).flatMap(\.files).map(\.path)) == ["stray.log"])
            #expect(plan(["\(Self.empty)/PN999_SRO110_0deg_123w.csv", "\(Self.empty)/run.log",
                          "\(Self.empty)/details/PN999_SRO110_0deg_123w_full.csv", "good/good.log"]).isEmpty)
        }
    }

    @Test("the test-only seeded drop names only folders inside the isolated config directory")
    func seededDropStaysInsideConfig() throws {
        let config = try Self.tempFolder("config")
        defer { try? FileManager.default.removeItem(at: config) }
        try FileManager.default.createDirectory(at: config.appending(path: "inbox_drop"), withIntermediateDirectories: true)
        try Self.write("inbox_drop\n../outside\n/etc\n", InboxSeededDrop.fileName, in: config)
        #expect(InboxSeededDrop.folders(configDirectory: config).map(\.lastPathComponent) == ["inbox_drop"])
        #expect(InboxSeededDrop.folders(configDirectory: nil).isEmpty)
    }

    @Test("an input folder inside the personal archive discards nothing")
    func archiveFolderDiscardsNothing() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.scenario()
            defer { try? FileManager.default.removeItem(at: input) }
            #expect(Self.plan(input, archiveRoots: ["PN": input.deletingLastPathComponent()]).isEmpty)
            #expect(Self.plan(input, archiveRoots: ["PN": input]).isEmpty)
        }
    }

    @Test("a confirmed run trashes the planned files only when they still have the planned bytes")
    func trashChecksBytes() throws {
        try withSeededRulesBook { _, _ in
            let input = try Self.scenario()
            let trash = try Self.tempFolder("trash")
            defer { [input, trash].forEach { try? FileManager.default.removeItem(at: $0) } }
            let groups = Self.plan(input)
            // The stray log gains bytes after the plan was made: it is kept.
            try Self.write("changed", "lonely/stray.log", in: input)
            let outcome = InboxPageDiscardPlanner.trash(groups) { url in
                try FileManager.default.moveItem(at: url, to: trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent))
            }
            let exists = { (path: String) in FileManager.default.fileExists(atPath: input.appending(path: path).path) }
            #expect(exists("\(Self.empty)/run.log") && exists("\(Self.empty)/PN999_SRO110_0deg_123w.csv"))
            #expect(exists("lonely/stray.log") && exists("good/good.log") && exists("good/PN999_SRO110_60deg_123w.csv"))
            #expect(exists("\(Self.empty)/nested/PN999_SRO110_90deg_123w.csv"))
            #expect(outcome.remaining.isEmpty)
            #expect(outcome.summary.contains("0 discarded") && outcome.summary.contains("1 changed"))
        }
    }
}
