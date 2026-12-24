import Foundation

/// The batch names a Library batch ID gives, in order: each identifier of an ID such as "PN108/SRO3", or the whole
/// ID when it names none.
enum LibraryBatchNames {
    static func names(of batchId: String) -> [String] {
        let names = RegistryIdentifierCell.parse(batchId).identifiers.map(\.raw)
        return names.isEmpty ? [batchId] : names
    }
}
