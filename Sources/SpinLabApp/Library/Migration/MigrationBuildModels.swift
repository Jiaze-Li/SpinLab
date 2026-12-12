import Foundation

// MARK: - WP8 — what a build records: the old→new map the report keeps (design-11 §3.3)

struct MigratedSampleMapping: Codable, Equatable {
    var oldKey: String
    var sampleUID: String
    var batchID: String
    var oldFolder: String
    var trashed: Bool
}

struct MigratedSourceMapping: Codable, Equatable {
    /// `<batch folder>/<sample folder>/<path below the sample folder>` in the source Library.
    var oldPath: String
    var sampleUID: String
    var sourceID: String
    var sha256: String
    var size: Int
    var fileName: String
    var datasetIDs: [String]
    /// Why no Dataset exists (`code: detail`); nil when the file was standardized.
    var sourceOnlyReason: String?
    var disposition: String?
    /// Set for General-folder Sources with no recorded V1 workflow (kept Source-only / workflow unknown).
    var workflowUnknownReason: String? = nil
}

struct MigrationBuildResult: Codable, Equatable {
    var samples: [MigratedSampleMapping] = []
    var sources: [MigratedSourceMapping] = []
}
