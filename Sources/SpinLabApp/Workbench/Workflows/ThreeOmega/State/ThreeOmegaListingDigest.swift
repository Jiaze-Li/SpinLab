import Foundation
import SpinLabDomain

/// What `analyze list` prints for the whole Library: counts and one line for each Batch. Every Dataset with its conditions is in
/// the file of `--out` (`ThreeOmegaReadOnlyAnalysis.Listing`), and a few of them are a question of their own (`ThreeOmegaListedRows`).
struct ThreeOmegaListingDigest: Codable, Equatable, Sendable {
    /// 3ω Sources without a Dataset that share the state of their standardization.
    struct Unread: Codable, Equatable, Sendable {
        var state: String
        var sources: Int
        var samples: [String]
    }

    /// 3ω Datasets that no update of a topic used or screened.
    struct NewToTopic: Codable, Equatable, Sendable {
        var topicID: String
        var latestUpdateID: String?
        var datasets: Int
        /// One line for each Sample; with the Dataset IDs while there are few.
        var samples: [String]

        private static let namedUpTo = 40

        init(topicID: String, latestUpdateID: String?, known: Set<String>, listing: ThreeOmegaReadOnlyAnalysis.Listing) {
            let new = listing.datasets.filter { !known.contains($0.datasetID) }
            (self.topicID, self.latestUpdateID, datasets) = (topicID, latestUpdateID, new.count)
            samples = Dictionary(grouping: new, by: \.sampleUID).values.sorted { ($0[0].sample, $0[0].sampleUID) < ($1[0].sample, $1[0].sampleUID) }.map { rows in
                "\(rows[0].sample): \(rows.count)" + (new.count <= Self.namedUpTo ? " (\(rows.map(\.datasetID).joined(separator: ", ")))" : "")
            }
        }
    }

    var schema = "spinlab.inbox-agent.analyze-list-digest/v1"
    var samples: Int
    var datasets: Int
    /// The Batch measured last first. That says nothing about the day it was imported or grown.
    var batches: [String]
    var sourcesWithoutDataset: [Unread]
    /// Datasets that are not named 3ω, by their confirmed type.
    var otherByType: [String: Int]
    var newToTopic: NewToTopic?
    /// How to ask for single Datasets.
    var more: String

    init(_ listing: ThreeOmegaReadOnlyAnalysis.Listing, newToTopic: NewToTopic?, more: String) {
        samples = Set(listing.datasets.map(\.sampleUID)).count
        datasets = listing.datasets.count
        let byBatch = Dictionary(grouping: listing.datasets, by: \.batchID)
        batches = byBatch.map { batch, rows in (batch, rows, rows.compactMap(\.measuredAt).max() ?? "") }.sorted { ($1.2, $0.0) < ($0.2, $1.0) }.map { batch, rows, _ in
            let names = Set(rows.map(\.sample)).sorted()
            let days = rows.compactMap(\.measuredAt).map { String($0.prefix(10)) }
            let kelvin = Set(rows.compactMap { TypedConditionAccessor.temperatureK(conditions: $0.conditions) }).sorted().map { String(format: "%g", $0) }
            return [
                batch, "Samples: \(names.joined(separator: ", "))", "\(rows.count) Datasets",
                days.min().map { first in first == days.max() ? "measured \(first)" : "measured \(first) to \(days.max() ?? first)" } ?? "day of measurement not recorded",
                kelvin.isEmpty ? "temperature not confirmed" : "\(kelvin.joined(separator: ", ")) K",
            ].joined(separator: " | ")
        }
        sourcesWithoutDataset = Dictionary(grouping: listing.sourcesWithoutDataset, by: \.state).sorted { $0.key < $1.key }.map { state, rows in
            Unread(state: state, sources: rows.count, samples: Set(rows.map(\.sample)).sorted())
        }
        otherByType = listing.otherByType.mapValues(\.datasets)
        self.newToTopic = newToTopic
        self.more = more
    }
}

/// The Datasets `analyze list` was asked for, for example one Sample at one temperature.
struct ThreeOmegaListedRows: Codable, Equatable, Sendable {
    struct Row: Codable, Equatable, Sendable {
        var datasetID: String
        var sample: String
        var sampleUID: String
        var fileName: String
        var measuredAt: String?
        var conditions: [String: String]
        /// Orders with a recorded signal, as the confirmed columns say; nil when `unread` says why.
        var harmonics: [Int]?
        var unread: String?
    }

    /// What was asked. Words are compared without regard to case.
    struct Filter: Equatable, Sendable {
        /// Samples by name, UID or Batch.
        var samples: [String] = []
        var temperatureK: Double?
        var harmonic: Int?
        var isEmpty: Bool { samples.isEmpty && temperatureK == nil && harmonic == nil }

        func names(_ sample: String, _ uid: String, _ batch: String) -> Bool {
            samples.isEmpty || samples.contains { name in [sample, uid, batch].contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
        }

        func includes(_ row: ThreeOmegaReadOnlyAnalysis.ListedDataset) -> Bool {
            guard names(row.sample, row.sampleUID, row.batchID) else { return false }
            guard let temperatureK else { return true }
            let tolerance = ThreeOmegaSampleComparison.Settings().temperatureToleranceK
            return TypedConditionAccessor.temperatureK(conditions: row.conditions).map { abs($0 - temperatureK) <= tolerance } ?? false
        }
    }

    var schema = "spinlab.inbox-agent.analyze-list-rows/v1"
    /// How many there are; `datasets` holds the first ones.
    var found: Int
    var datasets: [Row]
    var sourcesWithoutDataset: [ThreeOmegaReadOnlyAnalysis.ListedSource]
    var more: String?

    static let limit = 40

    init(_ rows: [Row], sources: [ThreeOmegaReadOnlyAnalysis.ListedSource]) {
        found = rows.count
        datasets = Array(rows.prefix(Self.limit))
        sourcesWithoutDataset = Array(sources.prefix(Self.limit))
        more = rows.count > Self.limit || sources.count > Self.limit ? "These are the first \(Self.limit). Name a Sample or a temperature, or give --out <file> for all." : nil
    }
}
