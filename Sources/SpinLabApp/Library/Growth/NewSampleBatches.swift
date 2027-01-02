import Foundation
import SpinLabCore

/// New Batches with their Samples and first Growth, as `new-samples check` and `new-samples create` read them (#894).
/// It says the same things as the New Sample window. It holds real sample data and is made outside the app.
struct NewSamplePlan: Codable, Sendable {
    static let schemaName = "spinlab.new-sample-plan/v1"

    struct Batch: Codable, Sendable {
        /// A UUID made with the plan. The Sample and Growth identities come from it, so a repeated run finds them.
        var submissionID: String
        var batchID: String
        /// One Sample each. An empty treatment means the Rules Book's untreated entry, as in the window.
        var substrates: [NewSampleFields.Substrate]
        var growthType: String
        /// Tag ID and the value as typed. A value that is not known is left out.
        var growth: [String: String]
        /// Stored as the Note of every Sample of the Batch.
        var note: String?
    }

    var schema: String
    var batches: [Batch]
}

struct NewSampleReport: Codable, Equatable, Sendable {
    static let schemaName = "spinlab.new-samples/v1"

    struct Sample: Codable, Equatable, Sendable {
        var sampleUID: String
        var substrate: String
    }

    struct Batch: Codable, Equatable, Sendable {
        var batchID: String
        /// ready | created | alreadyCreated | refused | notReached
        var state: String
        var reason: String?
        var samples: [Sample] = []
        var occurredOn: String?
        var parameters: [String: String] = [:]
        /// Fields of the Growth Type that stay without a value.
        var notGiven: [String] = []
    }

    var schema = NewSampleReport.schemaName
    /// checked | created | refused (nothing was written) | partial (stopped at the first failed write)
    var state: String
    var counts: [String: Int]
    var batches: [Batch]

    fileprivate init(state: String, batches: [Batch]) {
        self.state = state
        self.batches = batches
        counts = Dictionary(grouping: batches, by: \.state).mapValues(\.count)
    }
}

/// Creates the Batches of a plan through the creation entry of the New Sample window and the phone page. Nothing is
/// written unless every Batch passes, and a repeated run writes nothing. It never adds to a Batch it did not create.
struct NewSampleBatches {
    let store: LibraryStore
    let rootURL: URL
    let settings: LibrarySettings
    let rules: GrowthRules
    var choices = NativeSampleSubstrateChoices.current()
    var labOptions = NewSampleFields.labOptions()
    var materialOptions = NewSampleFields.growthMaterialOptions()

    private struct Prepared {
        var drafts: [CreateNativeSampleDraft]
        var growth: FirstGrowthRequest
        var normalized: GrowthNormalizationResult
        var notGiven: [String]
    }

    private struct Refusal: LocalizedError {
        var errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    func run(_ plan: NewSamplePlan, write: Bool) throws -> NewSampleReport {
        guard plan.schema == NewSamplePlan.schemaName else { throw AppError.validation("The plan is not a \(NewSamplePlan.schemaName) file") }
        guard !plan.batches.isEmpty else { throw AppError.validation("The plan names no Batch") }
        guard store.resolveLayout(at: rootURL) == .v2 else { throw AppError.validation("new-samples needs a V2 Library") }
        guard !choices.materials.isEmpty, !labOptions.isEmpty, !materialOptions.isEmpty else {
            throw AppError.validation("new-samples needs a Rules Book with substrate materials, Labs and growth materials to check the plan against")
        }
        guard Set(plan.batches.map { folder($0.batchID) }).count == plan.batches.count else { throw AppError.validation("The plan names a Batch more than once") }
        guard Set(plan.batches.map { $0.submissionID.lowercased() }).count == plan.batches.count else { throw AppError.validation("The plan uses a submissionID more than once") }
        let index = try store.readOnlyCompleteIndex(rootURL: rootURL)

        var prepared: [Prepared?] = []
        var results: [NewSampleReport.Batch] = []
        for planned in plan.batches {
            do {
                let ready = try prepare(planned)
                results.append(try check(planned, ready, index: index))
                prepared.append(ready)
            } catch {
                // failure-handled: the reason is part of the report, and one refused Batch stops the whole plan
                results.append(.init(batchID: planned.batchID, state: "refused", reason: error.localizedDescription))
                prepared.append(nil)
            }
        }
        if results.contains(where: { $0.state == "refused" }) { return .init(state: "refused", batches: results) }
        guard write else { return .init(state: "checked", batches: results) }

        for position in results.indices where results[position].state == "ready" {
            guard let batch = prepared[position] else { continue }
            let outcome = NativeSampleCreationService().createSamplesWithFirstGrowth(
                drafts: batch.drafts, growth: batch.growth, rootURL: rootURL, libraryStore: store, settings: settings, rules: rules)
            switch outcome {
            case .success:
                results[position].state = "created"
            case let .failure(error):
                results[position].state = "refused"
                results[position].reason = error.localizedDescription
                for later in results.indices where later > position && results[later].state == "ready" { results[later].state = "notReached" }
                return .init(state: "partial", batches: results)
            }
        }
        return .init(state: "created", batches: results)
    }

    /// The folder name decides whether two Batch IDs are the same Batch.
    private func folder(_ batchID: String) -> String {
        store.sanitizedPathComponent(batchID.trimmingCharacters(in: .whitespacesAndNewlines)).lowercased()
    }

    /// The same drafts and Growth fields as the window makes. What the window cannot enter, or would leave open, is refused.
    private func prepare(_ planned: NewSamplePlan.Batch) throws -> Prepared {
        guard UUID(uuidString: planned.submissionID) != nil else { throw Refusal("submissionID is not a UUID.") }
        if let violation = NativeSampleCreationService.validatePathComponentSafety(planned.batchID, label: "Batch ID") { throw Refusal(violation) }
        guard let first = planned.substrates.first else { throw Refusal("The Batch has no substrate.") }
        for substrate in planned.substrates {
            for (value, options, name) in [(substrate.treatment, choices.treatments + [""], "treatment"), (substrate.material, choices.materials, "material"),
                                           (substrate.orientation, choices.orientations, "orientation")] where !options.contains(value) {
                throw Refusal("Substrate \(name) '\(value)' is not in the Rules Book.")
            }
        }
        var fields = NewSampleFields()
        fields.batch = planned.batchID
        fields.substrateTreatment = first.treatment
        fields.substrateMaterial = first.material
        fields.substrateOrientation = first.orientation
        fields.extraSubstrates = Array(planned.substrates.dropFirst())
        fields.note = planned.note ?? ""
        let submission = planned.submissionID.lowercased()
        let drafts = try fields.makeSubstrateOnlyDrafts(sampleUID: SampleIdentityRule.uid(forSubmissionId: submission), choices: choices).get()

        guard let form = GrowthFormDefinition.make(rules: rules, growthTypeID: planned.growthType, labOptions: labOptions, materialOptions: materialOptions) else {
            throw Refusal("Unknown Growth Type '\(planned.growthType)'.")
        }
        if let unknown = planned.growth.keys.sorted().first(where: { key in !form.fields.contains { $0.tagID == key } }) {
            throw Refusal("'\(unknown)' is not a field of Growth Type \(planned.growthType).")
        }
        for field in form.fields where !field.options.isEmpty {
            if let value = planned.growth[field.tagID], !field.options.contains(value) { throw Refusal("\(field.label) '\(value)' is not in the Rules Book.") }
        }
        let raw = form.rawFields(from: planned.growth)
        let normalized = GrowthNormalizer.normalize(fields: raw, growthTypeID: planned.growthType, origin: .interactive, rules: rules, enforceRequired: true)
        guard normalized.isValid else { throw GrowthCommitError.validation(normalized.issues) }
        return Prepared(drafts: drafts, growth: FirstGrowthRequest(operationID: submission, growthTypeID: planned.growthType, fields: raw),
                        normalized: normalized, notGiven: form.fields.map(\.tagID).filter { normalized.provenance[$0] == nil })
    }

    private func check(_ planned: NewSamplePlan.Batch, _ prepared: Prepared, index: LibraryIndex) throws -> NewSampleReport.Batch {
        let uids = prepared.drafts.map(\.sampleUID)
        var state = "ready"
        if let batch = index.batches.first(where: { folder($0.id) == folder(planned.batchID) }) {
            let present = Set(index.samples.filter { $0.batchId == batch.id }.map { $0.sampleUID ?? $0.id })
            guard !present.isDisjoint(with: uids) else { throw Refusal("Batch \(batch.id) is already in the Library.") }
            let growths = try store.growth.loadGrowthRecord(batchID: batch.id, rootURL: rootURL).growths
            if !growths.isEmpty {
                // Throws when the plan's Growth is not the one that was created from this submission.
                let receipt = try store.growth.checkGrowthAppend(
                    GrowthAppendSubmission(operationID: prepared.growth.operationID, batchID: batch.id, growthTypeID: prepared.growth.growthTypeID,
                                           fields: prepared.growth.fields, sampleUIDs: uids, origin: prepared.growth.origin, orderCheck: .acknowledged),
                    rootURL: rootURL, rules: rules)
                guard receipt.replayed else { throw Refusal("Batch \(batch.id) is already in the Library with another growth.") }
                state = "alreadyCreated"
            }
        } else if let taken = index.samples.first(where: { uids.contains($0.sampleUID ?? $0.id) }) {
            throw Refusal("The submissionID was already used for Batch \(taken.batchId).")
        }
        return .init(batchID: planned.batchID, state: state,
                     samples: prepared.drafts.map { .init(sampleUID: $0.sampleUID, substrate: $0.substrateDescription) },
                     occurredOn: prepared.normalized.occurredOn, parameters: prepared.normalized.parameters.mapValues(\.canonicalText), notGiven: prepared.notGiven)
    }
}
