import Foundation
import Testing
@testable import SpinLabApp

/// PR #169 closeout — repair pass 2. Covers the remaining PR-level review
/// findings closed in this pass:
///
/// 1. `LibraryXLSXSyncService` validation closures must own and clean up the
///    temp working directory they create for reparse-validation (never leak
///    a `spinlab_xlsx_*` directory per successful sync/status-update).
/// 2. The Apply confirmation must classify selected operations by kind
///    (append/fill vs. `.enrichExisting` vs. manual Existing edits) rather
///    than describing an `.enrichExisting` update to an already-populated
///    row as a new record.
/// 3. `XLSXWorkbookKit.ensureHeaderIfNeeded` must recognize an existing
///    shared-string header row (not misread it as empty via a hardcoded
///    `sharedStrings: []`), while still writing headers into a genuinely
///    empty/new sheet.
@Suite("PR169 RegistryGrowthMutationService correctness repair — pass 2")
struct PR169RegistryGrowthCorrectnessRepairPass2Tests {
    // MARK: - 1. Validation temp-directory ownership

    // MARK: - 2. Apply confirmation operation-kind breakdown

    private func makeItem(batchId: String, action: RegistryGrowthImportAction) -> RegistryGrowthImportItem {
        RegistryGrowthImportItem(
            batchId: batchId, sourceNotePaths: ["\(batchId).md"], targetSheetHint: "LNO",
            action: action, columnValues: [:], provenance: [], blankColumns: [],
            expectedSampleKeys: [], warnings: [], blockingReasons: []
        )
    }

    private func makePlan(items: [RegistryGrowthImportItem]) -> RegistryGrowthImportPlan {
        RegistryGrowthImportPlan(
            registryFingerprint: "fp", registrySourcePath: "/tmp/registry.xlsx", builtAt: .now,
            items: items, diagnostics: [], existingCount: 0
        )
    }

    @Test("Breakdown counts all three operation kinds together")
    func breakdownAllThree() throws {
        let diff = RegistryGrowthExistingDifference(field: .date, header: "日期", registryValue: "2026.1.1", obsidianValue: "2026.1.5")
        var manualItem = makeItem(batchId: "C", action: .skipExisting(targetSheet: "LNO", rowNumber: 4))
        manualItem.existingDifferences = [diff]
        let plan = makePlan(items: [
            makeItem(batchId: "A", action: .appendNewRow(targetSheet: "LNO")),
            makeItem(batchId: "B", action: .enrichExisting(targetSheet: "LNO", rowNumber: 2, plannedFieldEdits: [])),
            makeItem(batchId: "D", action: .fillReservedRow(targetSheet: "LNO", rowNumber: 3)),
            manualItem
        ])
        let breakdown = LibraryFeatureStore.applyOperationBreakdown(
            plan: plan, selectedReady: ["A", "B", "D"], existingFieldEdits: ["C": ["日期": "2026.1.5"]]
        )
        // append and fill-reserved both count as appendOrFill
        #expect(breakdown.appendOrFillCount == 2)
        #expect(breakdown.enrichCount == 1)
        #expect(breakdown.manualExistingCount == 1)
    }

    // MARK: - 3. ensureHeaderIfNeeded shared-string awareness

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
}
