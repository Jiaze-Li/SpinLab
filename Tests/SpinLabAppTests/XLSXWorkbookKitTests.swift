import Foundation
import Testing
@testable import SpinLabApp

/// The `.xlsx` read and write steps that `LibraryXLSXSyncService` and `LibraryRegistryParser` rely on.
@Suite("XLSX workbook kit")
struct XLSXWorkbookKitTests {
    private func makeFixtureCopy(_ build: (URL) throws -> Void = RegistryGrowthXLSXFixture.build) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "XLSXKit-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "registry.xlsx")
        try build(url)
        return url
    }

    @Test("Source fingerprint unchanged since the transaction began → commit succeeds")
    func unchangedFingerprintCommitSucceeds() throws {
        let url = try makeFixtureCopy()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let expectedFingerprint = try XLSXWorkbookKit.contentFingerprint(of: url)
        let workDir = try XLSXWorkbookKit.prepareWorkingDirectory(for: url)
        defer { try? FileManager.default.removeItem(at: workDir) }

        #expect(throws: Never.self) {
            _ = try XLSXWorkbookKit.commitTransaction(
                workDir: workDir, sourceURL: url, expectedSourceFingerprint: expectedFingerprint
            ) { _ in }
        }
    }

    @Test("Source fingerprint changed before the replace step → commit aborts, live file keeps the newer (unexpected) version")
    func changedFingerprintAbortsCommit() throws {
        let url = try makeFixtureCopy()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        // Fingerprint + working copy captured at "transaction start" — as if
        // this were the plan-build/validation snapshot.
        let expectedFingerprint = try XLSXWorkbookKit.contentFingerprint(of: url)
        let workDir = try XLSXWorkbookKit.prepareWorkingDirectory(for: url)
        defer { try? FileManager.default.removeItem(at: workDir) }

        // A manual edit / cloud-sync change lands on the live file in the
        // window before the atomic replace actually runs.
        try "manually edited after transaction start".data(using: .utf8)!.write(to: url, options: .atomic)
        let liveBytesAfterManualEdit = try Data(contentsOf: url)

        #expect(throws: XLSXWorkbookKitError.self) {
            _ = try XLSXWorkbookKit.commitTransaction(
                workDir: workDir, sourceURL: url, expectedSourceFingerprint: expectedFingerprint
            ) { _ in }
        }
        #expect(try Data(contentsOf: url) == liveBytesAfterManualEdit, "aborted commit must never replace the live file, even with the version it didn't expect")
    }

    @Test("commitTransaction stages the candidate beside sourceURL, never in workDir's (system temp) directory")
    func transactionStagesCandidateBesideSource() throws {
        let url = try makeFixtureCopy()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        // `prepareWorkingDirectory` always unzips into system temp — a
        // different directory tree from the fixture's own (simulated
        // OneDrive/CloudStorage) directory. If the candidate ever gets
        // staged beside `workDir` instead of beside `sourceURL`, this
        // divergence makes the bug observable.
        let workDir = try XLSXWorkbookKit.prepareWorkingDirectory(for: url)
        defer { try? FileManager.default.removeItem(at: workDir) }
        #expect(workDir.deletingLastPathComponent() != url.deletingLastPathComponent())

        var observedCandidateDir: URL?
        _ = try XLSXWorkbookKit.commitTransaction(workDir: workDir, sourceURL: url) { candidateURL in
            observedCandidateDir = candidateURL.deletingLastPathComponent()
            #expect(FileManager.default.fileExists(atPath: candidateURL.path))
        }

        #expect(observedCandidateDir == url.deletingLastPathComponent(), "candidate must be staged in sourceURL's own directory")
        #expect(observedCandidateDir != workDir.deletingLastPathComponent(), "candidate must not be staged beside workDir (system temp)")
    }

    @Test("ensureHeaderIfNeeded recognizes an existing shared-string header row and does not rewrite it")
    func sharedStringHeaderIsNotRewritten() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
            <row r="1">
              <c r="A1" t="s"><v>0</v></c>
              <c r="B1" t="s"><v>1</v></c>
            </row>
          </sheetData>
        </worksheet>
        """
        var doc = try XMLDocument(xmlString: xml, options: [])
        let sharedStrings = ["timestamp", "status"]

        XLSXWorkbookKit.ensureHeaderIfNeeded(headers: ["timestamp", "status"], sharedStrings: sharedStrings, in: &doc)

        let row = try #require(doc.nodes(forXPath: "//*[local-name()='sheetData']/*[local-name()='row' and @r='1']").first as? XMLElement)
        #expect(row.children?.count == 2, "existing shared-string header cells must not be duplicated/rewritten")
        let map = XLSXWorkbookKit.headerColumnMap(in: doc, sharedStrings: sharedStrings)
        #expect(map["timestamp"] == "A")
        #expect(map["status"] == "B")
    }

    @Test("ensureHeaderIfNeeded still writes headers into a genuinely empty sheet")
    func emptySheetStillGetsHeaders() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData/>
        </worksheet>
        """
        var doc = try XMLDocument(xmlString: xml, options: [])

        XLSXWorkbookKit.ensureHeaderIfNeeded(headers: ["timestamp", "status"], sharedStrings: [], in: &doc)

        let map = XLSXWorkbookKit.headerColumnMap(in: doc, sharedStrings: [])
        #expect(map["timestamp"] == "A")
        #expect(map["status"] == "B")
    }

    @Test("A numeric date cell is still read when the workbook also carries sharedStrings.xml")
    func numericCellSurvivesSharedStringsWorkbook() throws {
        let url = try makeFixtureCopy(RegistryGrowthXLSXFixture.buildForNumericDateWithSharedStrings)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var settings = LibrarySettings.default
        settings.allowedBatchPrefixes = []
        let index = try withBundledRules { provider in
            try LibraryRegistryParser(ruleProvider: provider).parse(xlsxURL: url, settings: settings).index
        }
        let batch = try #require(index.batches.first { $0.id == "LNO1" })
        #expect(batch.metadata.values.contains("46236"), "the raw numeric cell text must be read, not silently dropped")
    }
}
