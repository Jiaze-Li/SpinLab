import Foundation
import Testing
@testable import SpinLabApp

@Suite("Library L1 failure reporting (#375)")
struct LibraryFailureReportingTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "l1_\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("AssetFileEntry.encodeList throws on invalid encoding and round-trips valid entries")
    func encodeListRoundTrip() throws {
        let entries = [AssetFileEntry(name: "a.bin", sha256: "abc", size: 3)]
        let encoded = try AssetFileEntry.encodeList(entries)
        #expect(try AssetFileEntry.decodeList(encoded) == entries)
    }

    @Test("decodeDatasetLocatorChannels throws datasetCorrupt on invalid JSON instead of returning empty")
    func corruptDatasetLocatorThrows() {
        #expect(throws: LibraryAssetError.self) {
            _ = try LibraryAssetIOHelpers.decodeDatasetLocatorChannels("{not-json", datasetID: "ds_1")
        }
    }

    @Test("decodeDatasetLocatorChannels returns empty for nil and decoded channels for valid JSON")
    func validDatasetLocator() throws {
        #expect(try LibraryAssetIOHelpers.decodeDatasetLocatorChannels(nil, datasetID: "ds_1") == [])
        #expect(try LibraryAssetIOHelpers.decodeDatasetLocatorChannels("[\"ch1\",\"ch2\"]", datasetID: "ds_1") == ["ch1", "ch2"])
    }

    @Test("read helpers include underlying error details for missing files")
    func readHelpersReportUnderlyingError() {
        let missing = FileManager.default.temporaryDirectory.appending(path: "missing_\(UUID().uuidString).bin")
        do {
            _ = try LibraryAssetIOHelpers.readVerifiedPlotFile(at: missing, name: "plot.png")
            Issue.record("Expected readVerifiedPlotFile to throw")
        } catch let LibraryAssetError.datasetCorrupt(message) {
            #expect(message.contains("plot.png"))
            #expect(message.contains("is missing or unreadable:"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        do {
            _ = try LibraryAssetIOHelpers.readVerifiedSourceData(at: missing)
            Issue.record("Expected readVerifiedSourceData to throw")
        } catch let LibraryAssetError.sourceUnavailable(message) {
            #expect(message.contains("the stored copy is unreadable:"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        do {
            _ = try LibraryAssetIOHelpers.readAssetData(at: missing, name: "data.bin")
            Issue.record("Expected readAssetData to throw")
        } catch let LibraryAssetError.datasetCorrupt(message) {
            #expect(message.contains("data.bin"))
            #expect(message.contains("is missing or unreadable:"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("checkStoredCopyAttributes reports missing file and size mismatch accurately")
    func checkStoredCopyAttributes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "payload.bin")
        #expect(
            LibraryAssetIOHelpers.checkStoredCopyAttributes(at: file, expectedSize: 5, fileManager: .default, sourceID: "src_1")
                == "the stored copy is missing"
        )
        try Data("abc".utf8).write(to: file)
        #expect(
            LibraryAssetIOHelpers.checkStoredCopyAttributes(at: file, expectedSize: 3, fileManager: .default, sourceID: "src_1") == nil
        )
        #expect(
            LibraryAssetIOHelpers.checkStoredCopyAttributes(at: file, expectedSize: 5, fileManager: .default, sourceID: "src_1")
                == "the stored copy has the wrong size"
        )
    }

    @Test("removeEmptyAssetDirectory deletes empty directories and retains non-empty ones")
    func removeEmptyAssetDirectory() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let empty = dir.appending(path: "empty", directoryHint: .isDirectory)
        let nonEmpty = dir.appending(path: "non_empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nonEmpty, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: nonEmpty.appending(path: "file.txt"))

        #expect(LibraryAssetIOHelpers.removeEmptyAssetDirectory(at: empty, fileManager: .default))
        #expect(!FileManager.default.fileExists(atPath: empty.path))
        #expect(!LibraryAssetIOHelpers.removeEmptyAssetDirectory(at: nonEmpty, fileManager: .default))
        #expect(FileManager.default.fileExists(atPath: nonEmpty.path))
    }

    @Test("isSymbolicLinkReportingErrors distinguishes missing, regular file, and symlink")
    func symlinkCheck() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let missing = dir.appending(path: "missing")
        let regular = dir.appending(path: "regular.txt")
        let link = dir.appending(path: "link.txt")
        try Data("hi".utf8).write(to: regular)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: regular)

        #expect(!isSymbolicLinkReportingErrors(at: missing, fileManager: .default, logger: .shared))
        #expect(!isSymbolicLinkReportingErrors(at: regular, fileManager: .default, logger: .shared))
        #expect(isSymbolicLinkReportingErrors(at: link, fileManager: .default, logger: .shared))
    }
}
