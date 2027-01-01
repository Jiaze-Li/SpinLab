import Foundation
import SpinLabCore

/// One collection of everything the phone page sent into one Library: the unified operations queue and the
/// legacy New Sample queue, through the same appliers as the desktop's own entry. The app window and the
/// background helper both call `run`, so a phone submission is written the same way whichever of them runs.
///
/// The caller holds the Library's write lease. Every write first checks that this process may still write
/// to the Library it started with (`stopReason`), so a run that lost its Library stops instead of writing
/// somewhere else.
struct PhoneIntakeRun {
    var rootURL: URL
    var libraryStore: LibraryStore
    var settings: LibrarySettings
    var choices: NativeSampleSubstrateChoices
    /// nil when Growth submissions cannot be applied here (not a V2 Library, or the Rules Book's Growth
    /// configuration is invalid); they then keep waiting.
    var growthApplier: PhoneGrowthApplier?
    var opsTransport: any PhoneOperationTransport
    var legacyTransport: any PendingSampleTransport
    var lease: LibraryWriteLease = .shared
    /// The caller's own reason to stop (the app window: another Library was chosen). nil while it may go on.
    var callerStopReason: () -> String? = { nil }

    struct Outcome {
        var summary: PhonePickupSummary
        /// Why the run stopped writing, re-checked after it ended; nil when the Library is still the target.
        var stopReason: String?
    }

    /// The Growth applier for a Library, or nil when Growth submissions must keep waiting.
    static func growthApplier(
        rootPath: String?, store: LibraryStore, settings: LibrarySettings, choices: NativeSampleSubstrateChoices,
        rules: Result<GrowthRules, Error>
    ) -> PhoneGrowthApplier? {
        guard LibraryLayoutRouter.isSupported(rootPath: rootPath), let rootPath, !rootPath.isEmpty, case let .success(rules) = rules else {
            return nil
        }
        return PhoneGrowthApplier(rootURL: URL(fileURLWithPath: rootPath, isDirectory: true), store: store,
                                  settings: settings, rules: rules, choices: choices)
    }

    func run() async throws -> Outcome {
        let libraryId = try LibraryIdentityService.ensureLibraryId(rootURL: rootURL, libraryStore: libraryStore)
        let stopReason: () -> String? = { [rootURL, lease, callerStopReason] in
            if let reason = callerStopReason() { return reason }
            guard lease.allowsWrite(to: rootURL), !lease.isReadOnly else { return LibraryWriteLease.readOnlyMessage }
            guard (try? LibraryIdentityService.readLibraryId(rootURL: rootURL)) == libraryId else {
                return "Target Library identity changed during phone pickup; aborted safely."
            }
            return nil
        }
        let store = libraryStore
        let root = rootURL
        let knownIDs: () -> Set<String> = {
            guard stopReason() == nil, let index = try? store.readOnlyCompleteIndex(rootURL: root) else { return [] }
            return Set(index.samples.flatMap { [$0.id] + ($0.sampleUID.map { [$0] } ?? []) })
        }
        let applyGrowth: ((String, PhoneGrowthEnvelope) -> PhoneGrowthOutcome)? = growthApplier.map { applier in
            { id, envelope in
                if let reason = stopReason() { return .failed(reason) }
                return applier.apply(submissionId: id, envelope: envelope)
            }
        }
        let settings = self.settings
        let create: (CreateNativeSampleDraft) -> CreateNativeSampleOutcome = { draft in
            if let reason = stopReason() { return .failure(error: .invalidInput(reason)) }
            return NativeSampleCreationService().createSample(draft: draft, rootURL: root, libraryStore: store, settings: settings)
        }

        var summary = PhonePickupSummary()
        do {
            summary = try await PhoneSamplePickup.pickUpOperations(
                transport: opsTransport, rootURL: rootURL, libraryStore: libraryStore, libraryId: libraryId,
                lease: lease, stopReason: stopReason, choices: choices, knownSampleIDs: knownIDs, applyGrowth: applyGrowth, create: create
            )
        } catch PhonePickupTransportError.unexpectedResponse(let message) where message == "status 404" {
            // A server without /api/desktop/ops: only the legacy queue below exists.
        }

        if stopReason() == nil {
            do {
                let legacy = try await PhoneSamplePickup.pickUp(
                    transport: legacyTransport, choices: choices, knownSampleIDs: knownIDs, applyGrowth: applyGrowth, create: create
                )
                summary.merge(legacy)
            } catch {
                summary.failed.append("Legacy queue: \(error.localizedDescription)")
            }
        }
        return Outcome(summary: summary, stopReason: stopReason())
    }
}

extension PhonePickupSummary {
    mutating func merge(_ other: PhonePickupSummary) {
        created += other.created
        applied += other.applied
        appliedPlans += other.appliedPlans
        rejected.append(contentsOf: other.rejected)
        failed.append(contentsOf: other.failed)
        markFailures += other.markFailures
        held.append(contentsOf: other.held)
        if let index = other.lastIndex { lastIndex = index }
    }
}
