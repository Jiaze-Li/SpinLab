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
}
