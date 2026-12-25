import Foundation

// MARK: - Tier 3 Library UI projections
// Presentation-layer types used by LibraryFeatureStore, Views, and ViewModels.
// Must not be used by the UseCase layer.

struct LibraryPreviewBatchGroup: Identifiable, Hashable {
    var id: String { batchId }
    var batchId: String
    var samples: [LibrarySample]
}

struct LibraryEditableKeyValue: Identifiable, Hashable {
    var id: String { key }
    var key: String
    var value: String
    /// Whether a Sample edit may change the value; `LibrarySampleEditService.makeDraft` asks the ownership rule.
    var isEditable = false
}

struct LibraryEditableNumericValue: Identifiable, Hashable {
    var id: String { key }
    var key: String
    var value: String
    var unit: String
}

struct LibrarySampleEditDraft: Hashable {
    var sampleId: String
    var batchId: String
    var baseUpdatedAt: Date
    var substrateTagsText: String
    var numericValues: [LibraryEditableNumericValue]
    var metadataValues: [LibraryEditableKeyValue]
}
