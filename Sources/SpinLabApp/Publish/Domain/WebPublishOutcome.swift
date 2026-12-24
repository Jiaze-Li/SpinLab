import Foundation

/// The result types of one whole-site publish: how it ended, where it failed and what it held back.

/// The step of the publish script that failed.
enum PublishFailureStage: String, Sendable, Equatable {
    case export
    case validate
    case check
    case conflict
    case publish
    case process
    case launch
}

enum PublishOutcome: Equatable, Sendable {
    case idle
    case running
    case noChanges
    /// Changes were committed and pushed to the web repository. Whether Cloudflare finished deploying is not known.
    case pushedToRemote
    /// Nothing was committed or pushed, because content that is on the web page would disappear.
    case held(WebPublishRemovals)
    case failed(stage: PublishFailureStage, summary: String)
}

struct PublishOutputLine: Sendable, Hashable {
    var kind: WebLibraryPublishOutputKind
    var line: String
}

enum WebLibraryPublishOutputKind: Sendable {
    case stdout
    case stderr
}

/// Published content the new export no longer has, by name, as `scripts/check_web_library_changes.py` reports it.
struct WebPublishRemovals: Codable, Equatable, Sendable {
    var samples: [String]
    var batches: [String]
    var results: [String]
    var growths: [String]
    /// Names exactly this set: a person's "publish anyway" lets this set through and no other.
    var fingerprint: String

    /// The kinds that lose something, with their names.
    var groups: [(label: String, names: [String])] {
        [("Samples", samples), ("Batches", batches), ("Results", results), ("Growth records", growths)].filter { !$0.1.isEmpty }
    }

    var summary: String {
        "Would disappear from the web page: " + groups.map { "\($0.label) \($0.names.count)" }.joined(separator: ", ") + "."
    }
}
