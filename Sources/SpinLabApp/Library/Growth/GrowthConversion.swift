import Foundation
import SpinLabCore

/// A reviewed reading of the old growth conditions of Batches that have no Growth record yet (`growths check` and
/// `growths convert`). It holds real sample data and is made and reviewed outside the app.
struct GrowthConversionPlan: Codable, Sendable {
    static let schemaName = "spinlab.growth-conversion-plan/v1"

    /// The stored text and numbers the reading was made from. The Batch is refused when they are different now.
    struct Reviewed: Codable, Equatable, Sendable {
        var metadata: [String: String]
        var numericDisplay: [String: String]
    }

    struct Field: Codable, Sendable {
        /// Tag ID or, without `readFrom`, a header the Growth rules know.
        var key: String
        var value: String
        /// The original text, when `value` is a reading of it.
        var readFrom: String?
        /// True when `value` says more than the original text (a year taken from the running order).
        var inferred: Bool?
    }

    struct Batch: Codable, Sendable {
        var batchID: String
        var growthType: String
        var fields: [Field]
        var reviewedBatch: Reviewed
        /// Every Sample of the Batch, by UID. All of them take part in the Growth.
        var reviewedSamples: [String: Reviewed]
    }

    var schema: String
    var batches: [Batch]
}

struct GrowthConversionReport: Codable, Equatable, Sendable {
    static let schemaName = "spinlab.growth-conversion/v1"

    struct Batch: Codable, Equatable, Sendable {
        var batchID: String
        /// ready | converted | alreadyConverted | refused | notReached
        var state: String
        var reason: String?
        var occurredOn: String?
        var parameters: [String: String] = [:]
        var pending: [GrowthPendingItem] = []
    }

    var schema = GrowthConversionReport.schemaName
    /// checked | converted | refused (nothing was written) | partial (stopped at the first failed write)
    var state: String
    var counts: [String: Int]
    var batches: [Batch]

    fileprivate init(state: String, batches: [Batch]) {
        self.state = state
        self.batches = batches
        counts = Dictionary(grouping: batches, by: \.state).mapValues(\.count)
    }
}

/// Turns the reviewed plan into one Growth per Batch through the shared commit boundary. Nothing is written unless
/// every Batch passes; a repeated run finds its own Growths and writes nothing. The old text and numbers stay stored.
struct GrowthConversion {
    static let operationID = "convert-old-growth-conditions/v1"

    let store: LibraryStore
    let rootURL: URL
    let rules: GrowthRules

    func run(_ plan: GrowthConversionPlan, write: Bool) throws -> GrowthConversionReport {
        guard plan.schema == GrowthConversionPlan.schemaName else { throw AppError.validation("The plan is not a \(GrowthConversionPlan.schemaName) file") }
        guard Set(plan.batches.map(\.batchID)).count == plan.batches.count else { throw AppError.validation("The plan names a Batch more than once") }
        let index = try store.readOnlyCompleteIndex(rootURL: rootURL)
        let batches = Dictionary(index.batches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let samples = Dictionary(grouping: index.samples, by: \.batchId)

        var results = plan.batches.map { check($0, batch: batches[$0.batchID], samples: samples[$0.batchID] ?? []) }
        if results.contains(where: { $0.state == "refused" }) { return .init(state: "refused", batches: results) }
        guard write else { return .init(state: "checked", batches: results) }

        for (position, planned) in plan.batches.enumerated() where results[position].state == "ready" {
            do {
                try store.growth.commitGrowthAppend(submission(planned), rootURL: rootURL, rules: rules)
                results[position].state = "converted"
            } catch {
                // failure-handled: reported per Batch; the Batches after it are not touched
                results[position].state = "refused"
                results[position].reason = error.localizedDescription
                for later in results.indices where later > position && results[later].state == "ready" { results[later].state = "notReached" }
                return .init(state: "partial", batches: results)
            }
        }
        return .init(state: "converted", batches: results)
    }

    private func check(_ planned: GrowthConversionPlan.Batch, batch: LibraryBatch?, samples: [LibrarySample]) -> GrowthConversionReport.Batch {
        func refused(_ reason: String) -> GrowthConversionReport.Batch { .init(batchID: planned.batchID, state: "refused", reason: reason) }
        // Without a Tag ID the original text could not be kept with its value.
        if let field = planned.fields.first(where: { $0.readFrom != nil && GrowthTagDictionary.tag($0.key) == nil }) {
            return refused("'\(field.key)' is a reading of other text and needs a Tag ID.")
        }
        do {
            let receipt = try store.growth.checkGrowthAppend(submission(planned), rootURL: rootURL, rules: rules)
            if !receipt.replayed {
                guard receipt.index == 0 else { return refused("This Batch already has Growth records.") }
                guard let batch, planned.reviewedBatch == .init(metadata: batch.metadata, numericDisplay: batch.numericDisplay) else {
                    return refused("The Batch is not the one that was reviewed; its text or numbers are different.")
                }
                let current = Dictionary(samples.map { ($0.sampleUID ?? $0.id, GrowthConversionPlan.Reviewed(metadata: $0.metadata, numericDisplay: $0.numericDisplay)) },
                                         uniquingKeysWith: { first, _ in first })
                guard planned.reviewedSamples == current else {
                    return refused("The Samples of this Batch are not the ones that were reviewed, or their values are different.")
                }
            }
            return .init(batchID: planned.batchID, state: receipt.replayed ? "alreadyConverted" : "ready", occurredOn: receipt.growth.occurredOn,
                         parameters: receipt.growth.parameters.mapValues(\.canonicalText), pending: receipt.growth.pending)
        } catch {
            // failure-handled: the reason is part of the report, and one refused Batch stops the whole conversion
            return refused(error.localizedDescription)
        }
    }

    private func submission(_ planned: GrowthConversionPlan.Batch) -> GrowthAppendSubmission {
        var provenance: [String: GrowthProvenance] = [:]
        for field in planned.fields {
            guard let text = field.readFrom else { continue }
            provenance[field.key] = GrowthProvenance(kind: field.inferred == true ? .inferred : .converted, raw: text, rule: "reviewed-reading")
        }
        return GrowthAppendSubmission(
            operationID: Self.operationID, batchID: planned.batchID, growthTypeID: planned.growthType,
            fields: planned.fields.map { GrowthRawField($0.key, $0.value) }, sampleUIDs: planned.reviewedSamples.keys.sorted(),
            origin: .historical(pldConventions: planned.growthType == GrowthTypeID.pld), orderCheck: .observedTail(nil), provenance: provenance
        )
    }
}
