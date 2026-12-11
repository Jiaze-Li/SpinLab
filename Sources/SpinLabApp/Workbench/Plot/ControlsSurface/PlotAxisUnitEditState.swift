import Foundation

/// Edit state of one axis unit field. A refused unit must put the last accepted unit back in
/// the field, so that text is remembered here instead of being re-read from a view snapshot.
struct PlotAxisUnitEditState: Equatable {
    private(set) var text: String
    private(set) var lastAccepted: String
    private(set) var isDirty = false
    /// True after an accepted commit until the model's new unit arrives (see `sync`).
    private(set) var awaitingModelUnit = false

    init(currentUnit: String) {
        text = currentUnit
        lastAccepted = currentUnit
    }

    mutating func edit(_ newText: String) {
        text = newText
        isDirty = true
    }

    /// Commits the dirty text. Returns the refusal reason, or nil when accepted or nothing to commit.
    /// A refusal restores the last accepted unit in the field.
    mutating func commit(_ onCommit: (String) -> String?) -> String? {
        guard isDirty else { return nil }
        isDirty = false
        if let reason = onCommit(text) {
            text = lastAccepted
            return reason
        }
        awaitingModelUnit = true
        return nil
    }

    /// Takes the model's current unit. While the user is typing (`isEditing`) it is kept out of the
    /// field unless an accepted commit is waiting for it.
    mutating func sync(currentUnit: String, isEditing: Bool) {
        guard !isEditing || awaitingModelUnit else { return }
        text = currentUnit
        lastAccepted = currentUnit
        isDirty = false
        awaitingModelUnit = false
    }
}
