import Foundation
import SpinLabCore

/// A phone submission of the Growth contract (design-growth-data-contract §5, C11). It rides the existing
/// pending queue as `fields` with a `kind`; the desktop stays the only formal writer. The raw text the
/// user typed is kept as is: the desktop re-normalizes and validates everything. For the unchanged cloud
/// queue (which still insists on the four legacy text fields) the page also fills `growthMaterial`,
/// `substrateMaterial` and `substrateOrientation`; the desktop ignores those for non-`newSample` kinds.
struct PhoneGrowthEnvelope: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case newSample, addLayer, editGrowth }

    var kind: Kind
    var batch: String
    var growthType: String
    /// Tag ID → raw text exactly as typed.
    var growth: [String: String]
    var rulesVersion: String?
    // newSample
    var substrateTreatment: String?
    var substrateMaterial: String?
    var substrateOrientation: String?
    var extraSubstrates: [NewSampleFields.Substrate]?
    var purpose: String?
    var note: String?
    // addLayer / editGrowth
    var sampleUIDs: [String]?
    /// The last Growth ID of the Batch the phone saw (nil = none). Proves the order an Add Layer was made against.
    var observedTail: String?
    var growthId: String?
    var basedOnFingerprint: String?

    var rawFields: [GrowthRawField] {
        growth.keys.sorted().compactMap { key in
            let value = (growth[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : GrowthRawField(key, value)
        }
    }

    /// Decodes only when the submission carries a `kind`; legacy submissions return nil.
    static func decode(fromFields data: Data) -> PhoneGrowthEnvelope? {
        let object: [String: Any]?
        do {
            object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch {
            AppLogger.shared.warning(.library, "Failed to parse phone growth payload JSON", metadata: [
                "error": error.localizedDescription
            ])
            return nil
        }
        guard let object, object["kind"] != nil else { return nil }
        do {
            return try JSONDecoder().decode(PhoneGrowthEnvelope.self, from: data)
        } catch {
            AppLogger.shared.warning(.library, "Failed to decode phone growth envelope", metadata: [
                "error": error.localizedDescription
            ])
            return nil
        }
    }
}

enum PhoneHoldReason: Equatable, Sendable {
    /// Later growths already involve the targets: the arrival order must not stand in for the real order.
    case orderUncertain(laterGrowthIDs: [String])
    /// The desktop Growth changed after the phone read it.
    case staleEdit(currentFingerprint: String)
    case participantChange(added: [String], removed: [String])
    /// Target gone, Trash, wrong Batch, unknown basis: nothing is applied; the user can only discard.
    case targetInvalid(String)
    /// Invalid or unconfigured input: waits (visible) until rules change or the user discards.
    case invalidInput(String)
    /// The Sample's Result value changed on desktop after the phone read its baseline.
    case staleResultValue(currentValue: Double?, baselineValue: Double?)
    /// The Result Definition's unit or qualifier changed after the phone read it.
    case resultDefinitionChanged(detail: String)
    /// The Sample's Note changed on desktop after the phone read its baseline.
    case noteConflict(detail: String)

    var isConfirmable: Bool {
        switch self {
        case .orderUncertain, .staleEdit, .participantChange, .staleResultValue, .resultDefinitionChanged, .noteConflict: return true
        case .targetInvalid, .invalidInput: return false
        }
    }

    var message: String {
        switch self {
        case let .orderUncertain(later): return "Later growths (\(later.count)) already involve these samples; confirm this one really happened after them."
        case .staleEdit: return "This growth was changed on the desktop after the phone read it (based on an older version)."
        case let .participantChange(added, removed): return "The sample list changes (added \(added.count), removed \(removed.count)); confirm the change."
        case let .targetInvalid(reason): return reason
        case let .invalidInput(reason): return reason
        case .staleResultValue: return "This Result value changed on the desktop after the phone read it."
        case let .resultDefinitionChanged(detail): return detail
        case let .noteConflict(detail): return detail
        }
    }

    var reasonCode: String {
        switch self {
        case .orderUncertain: return "orderUncertain"
        case .staleEdit: return "staleEdit"
        case .participantChange: return "participantChange"
        case .targetInvalid: return "targetInvalid"
        case .invalidInput: return "invalidInput"
        case .staleResultValue: return "staleValue"
        case .resultDefinitionChanged: return "definitionChanged"
        case .noteConflict: return "staleNotes"
        }
    }
}

enum PhoneGrowthDecision: Equatable, Sendable {
    case normal
    /// The user saw the held reason and confirmed: acknowledge the order, rebase an Edit on the current values
    /// and accept a participant change. Never available for `targetInvalid` / `invalidInput`.
    case confirmed
}

enum PhoneGrowthOutcome: Sendable {
    case applied(created: Int, index: LibraryIndex?)
    case held(PhoneHoldReason)
    case failed(String)
}

struct PhoneHeldResultDetail: Equatable, Sendable {
    var sampleUID: String
    var sampleDisplayName: String
    var definitionLabel: String
    var definitionName: String = ""
    var currentValue: Double?
    var baselineValue: Double?
    var requestedValue: Double?
    var unit: String
    var qualifier: String
    var phoneUnit: String = ""
}

struct PhoneHeldNoteDetail: Equatable, Sendable {
    var sampleUID: String
    var sampleDisplayName: String
    var currentNotes: String
    var currentNotesHash: String
    var requestedNotes: String
}

struct HeldPhoneSubmission: Equatable, Sendable, Identifiable {
    var id: String { submissionId }
    var submissionId: String
    /// Only Growth and New Sample submissions carry one; Result, Note and photo submissions carry their own detail.
    var envelope: PhoneGrowthEnvelope?
    var reason: PhoneHoldReason
    var unifiedOperation: PhonePendingOperation? = nil
    var resultDetail: PhoneHeldResultDetail? = nil
    var noteDetail: PhoneHeldNoteDetail? = nil
    var photoDetail: PhoneHeldPhotoDetail? = nil
}

/// What the confirmation sheet shows for a phone photo that is waiting (#263).
struct PhoneHeldPhotoDetail: Equatable, Sendable {
    var sampleUID: String
    var fileName: String
    var byteSize: Int64
}

/// Applies one phone Growth submission through the shared commit boundary. Replays are no-ops (the Growth
/// ID derives from the submission ID), so offline re-sends and repeated pickups never duplicate anything.
struct PhoneGrowthApplier {
    var rootURL: URL
    var store: LibraryStore
    var settings: LibrarySettings
    var rules: GrowthRules
    var choices: NativeSampleSubstrateChoices

    func apply(submissionId: String, envelope: PhoneGrowthEnvelope, decision: PhoneGrowthDecision = .normal) -> PhoneGrowthOutcome {
        switch envelope.kind {
        case .newSample: return applyNewSample(submissionId, envelope)
        case .addLayer: return applyAddLayer(submissionId, envelope, decision)
        case .editGrowth: return applyEdit(submissionId, envelope, decision)
        }
    }

    private func applyNewSample(_ submissionId: String, _ e: PhoneGrowthEnvelope) -> PhoneGrowthOutcome {
        var fields = NewSampleFields()
        fields.batch = e.batch
        fields.substrateTreatment = e.substrateTreatment ?? ""
        fields.substrateMaterial = e.substrateMaterial ?? ""
        fields.substrateOrientation = e.substrateOrientation ?? ""
        fields.extraSubstrates = e.extraSubstrates ?? []
        fields.purpose = e.purpose ?? ""
        fields.note = e.note ?? ""
        let drafts: [CreateNativeSampleDraft]
        switch fields.makeSubstrateOnlyDrafts(sampleUID: SampleIdentityRule.uid(forSubmissionId: submissionId), choices: choices) {
        case let .success(made): drafts = made
        case let .failure(error): return .held(.invalidInput(error.localizedDescription))
        }
        let outcome = NativeSampleCreationService().createSamplesWithFirstGrowth(
            drafts: drafts, growth: FirstGrowthRequest(operationID: submissionId, growthTypeID: e.growthType, fields: e.rawFields),
            rootURL: rootURL, libraryStore: store, settings: settings, rules: rules)
        switch outcome {
        case let .success(result): return .applied(created: result.replayed ? 0 : result.samples.count, index: result.index)
        case let .failure(.growthRejected(.validation(issues))): return .held(.invalidInput(issues.map { $0.errorDescription ?? $0.detail }.joined(separator: "; ")))
        case let .failure(.invalidInput(reason)): return .held(.invalidInput(reason))
        case let .failure(error): return .failed(error.localizedDescription)
        }
    }

    private func applyAddLayer(_ submissionId: String, _ e: PhoneGrowthEnvelope, _ decision: PhoneGrowthDecision) -> PhoneGrowthOutcome {
        let submission = GrowthAppendSubmission(
            operationID: submissionId, batchID: e.batch, growthTypeID: e.growthType, fields: e.rawFields, sampleUIDs: e.sampleUIDs ?? [],
            origin: .interactive, orderCheck: decision == .confirmed ? .acknowledged : .observedTail(e.observedTail))
        do {
            _ = try store.growth.commitGrowthAppend(submission, rootURL: rootURL, rules: rules)
            return .applied(created: 0, index: nil)
        } catch let error as GrowthCommitError { return map(error) }
        catch { return .failed(error.localizedDescription) }
    }

    private func applyEdit(_ submissionId: String, _ e: PhoneGrowthEnvelope, _ decision: PhoneGrowthDecision) -> PhoneGrowthOutcome {
        guard let growthID = e.growthId else { return .held(.targetInvalid("The edit does not name a growth.")) }
        var based = e.basedOnFingerprint ?? ""
        if decision == .confirmed, let current = (try? store.growth.loadGrowthRecord(batchID: e.batch, rootURL: rootURL))?.growths.first(where: { $0.id == growthID }) {
            based = current.fingerprint
        }
        let submission = GrowthEditSubmission(
            operationID: submissionId, batchID: e.batch, growthID: growthID, basedOnFingerprint: based, growthTypeID: e.growthType,
            fields: e.rawFields, sampleUIDs: e.sampleUIDs ?? [], confirmedParticipantChange: decision == .confirmed, origin: .interactive)
        do {
            _ = try store.growth.commitGrowthEdit(submission, rootURL: rootURL, rules: rules)
            return .applied(created: 0, index: nil)
        } catch let error as GrowthCommitError { return map(error) }
        catch { return .failed(error.localizedDescription) }
    }

    private func map(_ error: GrowthCommitError) -> PhoneGrowthOutcome {
        switch error {
        case let .orderUncertain(later): return .held(.orderUncertain(laterGrowthIDs: later))
        case let .staleEdit(fingerprint): return .held(.staleEdit(currentFingerprint: fingerprint))
        case let .participantChangeNeedsConfirmation(added, removed): return .held(.participantChange(added: added, removed: removed))
        case .validation: return .held(.invalidInput(error.localizedDescription))
        case .growthNotFound, .batchNotFound, .sampleNotFound, .sampleTrashed, .sampleNotInBatch, .unknownOrderBasis, .noParticipants,
             .duplicateSampleUIDs, .noLiveParticipantRemains, .sampleUnreadable:
            return .held(.targetInvalid(error.localizedDescription))
        case .requiresV2Library, .batchUnreadable, .unsupportedGrowthSchema, .operationConflict:
            return .failed(error.localizedDescription)
        }
    }
}
