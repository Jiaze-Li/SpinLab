import Foundation

/// The one rule for a measurement with no data (#638), shared by the Inbox page and the Agent's preview.
///
/// A measurement is empty when its analysis input is 0 bytes and so is every PPMS slim copy paired with it: any
/// non-empty data file makes it a real measurement. A file whose bytes are not on this Mac (cloud placeholder) or that
/// cannot be read is never empty: its size is unknown. A `.log` that belongs to no measurement is a stray log; whether
/// it is discarded depends on the measurements of its folder, which the caller knows.
enum InboxEmptyMeasurementRule {
    static let logExtension = "log"

    struct EmptyMeasurement: Equatable {
        var input: URL
        /// The PPMS slim copies of `input` (empty as well).
        var slimCopies: [URL]
    }

    /// The empty measurements among `candidates` (every analysis-input-capable file, slim copies included).
    /// `bytes` gives a file's size, or nil when it is not on this Mac or cannot be read.
    static func emptyMeasurements(candidates: [URL], bytes: (URL) -> Int64?) -> [EmptyMeasurement] {
        let inputs = InboxImportFilterService.droppingSlimCopiesOfFullExports(candidates)
        let inputPaths = Set(inputs.map { $0.standardizedFileURL.path })
        var slimsByInput: [String: [URL]] = [:]
        for slim in candidates where !inputPaths.contains(slim.standardizedFileURL.path) {
            slimsByInput[InboxImportFilterService.fullExportPath(forSlim: slim), default: []].append(slim)
        }
        return inputs.compactMap { input in
            let slims = slimsByInput[input.standardizedFileURL.path] ?? []
            guard bytes(input) == 0, slims.allSatisfy({ bytes($0) == 0 }) else { return nil }
            return EmptyMeasurement(input: input, slimCopies: slims)
        }
    }

    static func isLog(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == logExtension
    }
}
