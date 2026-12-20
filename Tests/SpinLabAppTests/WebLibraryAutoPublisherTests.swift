import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("Web Library Auto Publisher", .serialized)
struct WebLibraryAutoPublisherTests {
    /// Stand-in for the app: counts publishes, and lets the test decide when the wait ends.
    /// Uses `[weak self]` and observable-event continuations instead of wall time or yield counts (#597).
    @MainActor
    final class Harness {
        var running = false
        var started = 0
        var sleepCount = 0
        private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
        private var latestWaiterID: UUID?
        private var sleepObservers: [(Int, CheckedContinuation<Void, Never>)] = []
        private var startObservers: [(Int, CheckedContinuation<Void, Never>)] = []

        lazy var publisher = WebLibraryAutoPublisher(
            delay: .seconds(5),
            isPublishing: { [weak self] in self?.running ?? false },
            startPublish: { [weak self] in
                guard let self else { return }
                self.started += 1
                self.running = true
                self.notifyStartObservers()
            },
            sleep: { [weak self] _ in
                let id = UUID()
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        guard let self else {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        self.waiters[id] = continuation
                        self.latestWaiterID = id
                        self.sleepCount += 1
                        self.notifySleepObservers()
                    }
                } onCancel: {
                    Task { @MainActor [weak self] in
                        self?.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
                    }
                }
            }
        )

        func waitForSleepCount(_ count: Int) async {
            if sleepCount >= count { return }
            await withCheckedContinuation { continuation in
                sleepObservers.append((count, continuation))
            }
        }

        func waitForStarted(_ count: Int) async {
            if started >= count { return }
            await withCheckedContinuation { continuation in
                startObservers.append((count, continuation))
            }
        }

        /// Ends the wait that is still counting (the newest one).
        func endWait() {
            guard let id = latestWaiterID, let waiter = waiters.removeValue(forKey: id) else { return }
            waiter.resume()
        }

        private func notifySleepObservers() {
            var remaining: [(Int, CheckedContinuation<Void, Never>)] = []
            for (target, continuation) in sleepObservers {
                if sleepCount >= target {
                    continuation.resume()
                } else {
                    remaining.append((target, continuation))
                }
            }
            sleepObservers = remaining
        }

        private func notifyStartObservers() {
            var remaining: [(Int, CheckedContinuation<Void, Never>)] = []
            for (target, continuation) in startObservers {
                if started >= target {
                    continuation.resume()
                } else {
                    remaining.append((target, continuation))
                }
            }
            startObservers = remaining
        }
    }

    @Test("A save starts one publish after the wait, not before")
    @MainActor func saveStartsOnePublish() async {
        let h = Harness()
        h.publisher.requestPublish()
        await h.waitForSleepCount(1)
        #expect(h.started == 0)
        h.endWait()
        await h.waitForStarted(1)
        #expect(h.started == 1)
    }

    @Test("Saves in a row become one publish")
    @MainActor func savesInARowMakeOnePublish() async {
        let h = Harness()
        h.publisher.requestPublish()
        await h.waitForSleepCount(1)
        h.publisher.requestPublish()
        await h.waitForSleepCount(2)
        h.publisher.requestPublish()
        await h.waitForSleepCount(3)
        h.endWait()
        await h.waitForStarted(1)
        #expect(h.started == 1)
    }

    @Test("Saves in a row become one publish under parallel load (#597)")
    @MainActor func savesInARowMakeOnePublishUnderLoad() async {
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<50 {
                group.addTask { @MainActor in
                    let h = Harness()
                    h.publisher.requestPublish()
                    await h.waitForSleepCount(1)
                    h.publisher.requestPublish()
                    await h.waitForSleepCount(2)
                    h.publisher.requestPublish()
                    await h.waitForSleepCount(3)
                    h.endWait()
                    await h.waitForStarted(1)
                    #expect(h.started == 1)
                }
            }
        }
    }

    @Test("Deallocating Harness with pending sleep does not crash (#597)")
    @MainActor func deallocatingHarnessWithPendingSleepDoesNotCrash() async {
        var publisher: WebLibraryAutoPublisher?
        do {
            let h = Harness()
            publisher = h.publisher
            h.publisher.requestPublish()
            await h.waitForSleepCount(1)
        }
        // `h` is deallocated here while `publisher`'s timer task is still suspended in `sleep`.
        publisher?.requestPublish()
        await Task.yield()
        #expect(publisher != nil)
    }

    @Test("A save during a running publish gets one more publish when it ends")
    @MainActor func saveDuringPublishIsNotLost() async {
        let h = Harness()
        h.running = true
        h.publisher.requestPublish()
        await h.waitForSleepCount(1)
        h.endWait()
        await Task.yield()
        #expect(h.started == 0)           // not started on top of the running one
        h.running = false
        h.publisher.publishFinished()
        await h.waitForStarted(1)
        #expect(h.started == 1)           // owed publish runs now
        h.running = false
        h.publisher.publishFinished()
        await Task.yield()
        #expect(h.started == 1)           // nothing more owed
    }

    @Test("A publish ending with nothing owed starts nothing")
    @MainActor func nothingOwedStartsNothing() async {
        let h = Harness()
        h.publisher.publishFinished()
        await Task.yield()
        #expect(h.started == 0)
    }

    @Test("A publish ending while the wait is still counting leaves it to the timer")
    @MainActor func finishedDuringWaitLeavesItToTheTimer() async {
        let h = Harness()
        h.publisher.requestPublish()
        await h.waitForSleepCount(1)
        h.publisher.publishFinished()
        await Task.yield()
        #expect(h.started == 0)
        h.endWait()
        await h.waitForStarted(1)
        #expect(h.started == 1)
    }
}

/// The Rules Panel tells the app which section was saved, and only after the save really happened.
@MainActor
@Suite("Rules save reports the saved section", .serialized, .rulesGlobalState)
struct RulesSaveSectionCallbackTests {
    private func writeBook(to paths: RulesConfigPaths) throws {
        try FileManager.default.createDirectory(at: paths.configDirectoryURL, withIntermediateDirectories: true)
        try #"{"version":1,"import":{"supportedFileExtensions":["csv"],"ignoredFileExtensions":["gph"]}}"#
            .data(using: .utf8)!.write(to: paths.importFiltersURL)
        try #"{"version":1,"tokenization":{"separators":"_","caseFold":"preserve"},"sources":["file"],"channel":{"aliases":{}}}"#
            .data(using: .utf8)!.write(to: paths.filenameTokenizationURL)
        try #"{"version":4,"sampleId":{"batchPrefixes":["PN"]},"substrate":{"materials":[],"treatments":[],"orientations":[]}}"#
            .data(using: .utf8)!.write(to: paths.sampleIdentificationURL)
        try #"{"version":1,"workflows":[{"id":"MR","displayName":"MR","matchRules":[{"scope":"tokens","type":"equals","value":"MR"}]}],"measurementTagRules":[]}"#
            .data(using: .utf8)!.write(to: paths.workflowURL)
    }

    @Test("A successful save reports its section once; a refused save reports nothing")
    func reportsOnlySuccessfulSaves() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SL-save-callback-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = RulesConfigPaths(configDirectoryURL: dir)
        try writeBook(to: paths)
        let savedPaths = RuleLoader.currentBookPaths
        RuleLoader.configure(bookPaths: paths, internalPaths: AppInternalPaths())
        defer { RuleLoader.configure(bookPaths: savedPaths, internalPaths: AppInternalPaths()) }

        var reported: [RulesPanelSection] = []
        let store = RulesManagementStore(onSectionSaved: { reported.append($0) }, rulesBookPaths: paths)
        store.present()
        store.selectSection(.importFilters)

        var draft = try #require(store.importFiltersDraft)
        draft.config.supportedFileExtensions = ["csv", "ibw"]
        store.updateImportFilters(draft)
        guard case .saved = store.saveCurrent() else { Issue.record("Expected .saved"); return }
        #expect(reported == [.importFilters])

        // The same extension in both lists is refused, so nothing is reported.
        draft.config.supportedFileExtensions = ["csv", "ibw"]
        draft.config.ignoredFileExtensions = ["ibw"]
        store.updateImportFilters(draft)
        if case .saved = store.saveCurrent() { Issue.record("Overlap should have been refused") }
        #expect(reported == [.importFilters])
    }
}

@Suite("Web library publish after a Rules Book save")
struct WebLibraryPublishAfterRulesSaveTests {
    @Test("Nothing publishes while automatic publishing is off")
    func disabledNeverPublishes() {
        for section in RulesPanelSection.allCases {
            #expect(!PublishFeatureStore.shouldAutoPublishAfterRulesSave(section: section, autoPublishEnabled: false))
        }
    }

    @Test("When on, only the two sections the phone page reads publish")
    func enabledPublishesForPhoneSections() {
        for section in RulesPanelSection.allCases {
            let expected = section == .sampleIdentification || section == .libraryRegistry
            #expect(PublishFeatureStore.shouldAutoPublishAfterRulesSave(section: section, autoPublishEnabled: true) == expected)
        }
    }
}
