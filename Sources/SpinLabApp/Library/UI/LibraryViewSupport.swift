import SwiftUI

struct SearchResultItem: Identifiable, Hashable {
    var id: String { "\(prefix)|\(sample.id)" }
    let prefix: String
    let sample: LibrarySample
    /// 1-based Growth layer that satisfied the growth conditions (nil when no growth condition was set).
    var matchedLayer: Int? = nil
}

struct SampleDetailSections {
    let sampleFields: [DetailField]
    let substrateFields: [DetailField]
    let numericFields: [DetailField]
    let metadataFields: [DetailField]

    var allFields: [DetailField] {
        sampleFields + substrateFields + numericFields + metadataFields
    }
}

struct DetailField: Hashable {
    let label: String
    let value: String
    var monospaced: Bool = false
    var fullWidth: Bool = false
}

/// What the last Library action reported: its error, otherwise its message.
struct LibraryActionMessage: View {
    @AppContext private var appState: any LibraryAppContext

    var body: some View {
        if let error = appState.library.libraryDrawerError {
            Text(error)
                .font(.callout)
                .foregroundStyle(.red)
        } else if let message = appState.library.libraryDrawerMessage {
            Text(message)
                .font(.callout)
        }
    }
}
