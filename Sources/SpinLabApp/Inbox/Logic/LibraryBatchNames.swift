import Foundation

/// The batch names a Library batch ID gives, in order: each name of an ID such as "PN108/SRO3" (letters, then digits;
/// anything else between the slashes is left out), or the whole ID when it holds none.
enum LibraryBatchNames {
    static func names(of batchId: String) -> [String] {
        let names = batchId.split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter(isName)
        return names.isEmpty ? [batchId] : names
    }

    private static func isName(_ text: String) -> Bool {
        let letters = text.prefix(while: \.isLetter)
        let digits = text[letters.endIndex...]
        return !letters.isEmpty && !digits.isEmpty && digits.allSatisfy(\.isNumber)
    }
}
