import Foundation
import SpinLabCore
import Testing

/// Compatibility of stored Library JSON with existing files.
struct LibraryJSONTests {
    @Test func readsAndReproducesExistingDateBytes() throws {
        let bytes = Data("""
        {
          "a" : "1970-01-01T00:00:00Z",
          "z" : "2001-01-01T00:00:00Z"
        }
        """.utf8)
        let dates = try LibraryJSON.decoder().decode([String: Date].self, from: bytes)
        #expect(dates == ["a": Date(timeIntervalSince1970: 0), "z": Date(timeIntervalSinceReferenceDate: 0)])
        #expect(try LibraryJSON.encoder().encode(dates) == bytes)
    }

    @Test func compactMigrationRecordsKeepISODateStrings() throws {
        let bytes = try LibraryJSON.encoder(.compactISO).encode([Date(timeIntervalSince1970: 0)])
        #expect(bytes == Data(#"["1970-01-01T00:00:00Z"]"#.utf8))
    }

    @Test func manifestsKeepFoundationDatesAndSortedKeys() throws {
        let bytes = try LibraryJSON.encoder(.manifest).encode(["z": Date(timeIntervalSinceReferenceDate: 1), "a": Date(timeIntervalSinceReferenceDate: 0)])
        #expect(bytes == Data("""
        {
          "a" : 0,
          "z" : 1
        }
        """.utf8))
    }

    /// A round trip alone cannot detect a second copy of the date policy or a lease bypass.
    @Test func storageUsesSharedDatesAndAtomicWrites() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let library = root.appending(path: "Sources/SpinLabApp/Library")
        for file in try requiredSwiftFiles(under: library) {
            let code = try String(contentsOf: file, encoding: .utf8)
                .split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            if file.pathComponents.contains("Storage") {
                #expect(code.range(of: #"\.date(?:En|De)codingStrategy\s*="#, options: .regularExpression) == nil, "\(file.lastPathComponent)")
            }
            let bypass = #"options\s*:\s*\[?\s*\.atomic\b"#
            #expect(code.range(of: bypass, options: .regularExpression) == nil, "\(file.lastPathComponent)")
        }
    }
}
