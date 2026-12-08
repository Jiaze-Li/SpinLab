import CoreXLSX
import Foundation
import SpinLabCore

/// Executes a subset of a previously-built `RegistryGrowthImportPlan`
/// against the real Registry workbook. This is the only type in Phase 5A
/// allowed to write to the Registry — the planner never does (spec §1/§22).
///
/// Deliberately separate from `LibraryXLSXSyncService.syncEditedSample`
/// (spec §11): that method mutates an *existing* Sample's row under the
/// Phase 3A ownership guard; this service creates/fills *Batch growth*
/// rows, a different mutation semantic entirely. Both reuse the same
/// low-level OOXML primitives (`XLSXWorkbookKit`), never each other's
/// higher-level entry points.
struct RegistryGrowthMutationService {
    private let fileManager = FileManager.default
    /// Injectable so tests can supply an isolated rule source (bundled/temp
    /// Rules Book) instead of racing other tests through the mutable
    /// `SpinLabRuleProvider.shared` singleton — see
    /// docs/architecture/TESTING_STRATEGY.md "Rules Test Guidance".
    /// Production call sites use the default.
    private let ruleProvider: any SpinLabRuleProviding

    init(ruleProvider: any SpinLabRuleProviding = SpinLabRuleProvider.shared) {
        self.ruleProvider = ruleProvider
    }

    func apply(
        plan: RegistryGrowthImportPlan,
        selectedBatchIds: [String],
        existingFieldEdits: [RegistryGrowthExistingFieldEdit] = [],
        registryURL: URL
    ) throws -> RegistryGrowthApplyResult {
        try LibraryWriteLease.shared.ensureWritable(registryURL)
        try LibraryWriteLease.shared.ensureLibraryWritable()
        // TOCTOU guard (spec §3): the plan is a snapshot. If the workbook
        // changed since the plan was built — including a manual edit the
        // planner never saw — abort before touching anything.
        let currentFingerprint = try XLSXWorkbookKit.contentFingerprint(of: registryURL)
        guard currentFingerprint == plan.registryFingerprint else {
            throw RegistryGrowthMutationError.staleFingerprint(planFingerprint: plan.registryFingerprint, currentFingerprint: currentFingerprint)
        }

        var itemsByBatchId: [String: RegistryGrowthImportItem] = [:]
        for item in plan.items { itemsByBatchId[item.batchId] = item }

        var selectedItems: [RegistryGrowthImportItem] = []
        for batchId in selectedBatchIds {
            guard let item = itemsByBatchId[batchId] else {
                throw RegistryGrowthMutationError.itemNotFound(batchId: batchId)
            }
            guard item.isExecutable else {
                throw RegistryGrowthMutationError.itemNotExecutable(batchId: batchId, action: String(describing: item.action))
            }
            selectedItems.append(item)
        }

        // Existing field edits (Phase 5C): every edit must correspond to an
        // actual `.skipExisting` plan item, name that item's own planned
        // sheet/row, and name a field that was actually a structured
        // difference on this plan — never an arbitrary client-supplied
        // sheet/row/header (spec §7.6). A `.skipExisting` item with zero
        // edits never appears here and is never touched.
        var validatedEdits: [RegistryGrowthExistingFieldEdit] = []
        for edit in existingFieldEdits {
            guard let item = itemsByBatchId[edit.batchId] else {
                throw RegistryGrowthMutationError.itemNotFound(batchId: edit.batchId)
            }
            guard case let .skipExisting(planSheet, planRow) = item.action else {
                throw RegistryGrowthMutationError.itemNotExecutable(batchId: edit.batchId, action: String(describing: item.action))
            }
            guard edit.targetSheet == planSheet, edit.rowNumber == planRow else {
                throw RegistryGrowthMutationError.rowValidationFailed(batchId: edit.batchId, reason: "Existing field edit's sheet/row does not match the planned Existing row.")
            }
            guard edit.field != .batchId else {
                throw RegistryGrowthMutationError.rowValidationFailed(batchId: edit.batchId, reason: "编号 may not be edited through the Existing reconciliation editor.")
            }
            guard let diff = item.existingDifferences.first(where: { $0.header == edit.columnHeader && $0.field == edit.field }) else {
                throw RegistryGrowthMutationError.rowValidationFailed(batchId: edit.batchId, reason: "No planned structured difference for column \(edit.columnHeader).")
            }
            guard diff.registryValue == edit.originalRegistryValue else {
                throw RegistryGrowthMutationError.rowValidationFailed(batchId: edit.batchId, reason: "Planned original Registry value for \(edit.columnHeader) is stale.")
            }
            let trimmedFinal = edit.finalValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedFinal.isEmpty else {
                throw RegistryGrowthMutationError.rowValidationFailed(batchId: edit.batchId, reason: "Final value for \(edit.columnHeader) must not be empty.")
            }
            var validated = edit
            validated.finalValue = trimmedFinal
            validatedEdits.append(validated)
        }

        // Planner-computed safe enrichments (Phase 5.4.5, spec §6): every
        // selected `.enrichExisting` item's `plannedFieldEdits` is trusted
        // to name that same item's own sheet/row/field — the planner is the
        // only producer of this action, unlike user-authored
        // `existingFieldEdits` above, which come from arbitrary caller
        // input and so need the fuller cross-check. Still re-validated here
        // (never batchId, never empty) and kept in a separate list so the
        // apply result can report enrichment counts distinctly from manual
        // Existing edits (spec §9) even though both share the same
        // low-level per-cell write path below.
        var validatedEnrichmentEdits: [RegistryGrowthExistingFieldEdit] = []
        for item in selectedItems {
            guard case let .enrichExisting(planSheet, planRow, plannedFieldEdits) = item.action else { continue }
            for edit in plannedFieldEdits {
                guard edit.batchId == item.batchId, edit.targetSheet == planSheet, edit.rowNumber == planRow else {
                    throw RegistryGrowthMutationError.rowValidationFailed(batchId: item.batchId, reason: "Planned enrichment edit's sheet/row does not match the planned Existing row.")
                }
                guard edit.field != .batchId else {
                    throw RegistryGrowthMutationError.rowValidationFailed(batchId: item.batchId, reason: "编号 may not be edited through automatic enrichment.")
                }
                let trimmedFinal = edit.finalValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedFinal.isEmpty else {
                    throw RegistryGrowthMutationError.rowValidationFailed(batchId: item.batchId, reason: "Planned enrichment value for \(edit.columnHeader) must not be empty.")
                }
                var validated = edit
                validated.finalValue = trimmedFinal
                validatedEnrichmentEdits.append(validated)
            }
        }

        guard !selectedItems.isEmpty || !validatedEdits.isEmpty else {
            return RegistryGrowthApplyResult(appliedBatchIds: [], backupPath: "")
        }

        let allEdits = validatedEdits + validatedEnrichmentEdits

        // No sheet creation, ever (spec §15) — every selected item's/edit's
        // target sheet must already exist in the live workbook, re-checked
        // here independent of what the plan recorded.
        let liveSheetNames = try Self.sheetNames(of: registryURL)
        for item in selectedItems {
            guard let sheet = item.targetSheetHint, liveSheetNames.contains(sheet) else {
                throw RegistryGrowthMutationError.targetSheetMissing(sheetName: item.targetSheetHint ?? "?")
            }
        }
        for edit in allEdits {
            guard liveSheetNames.contains(edit.targetSheet) else {
                throw RegistryGrowthMutationError.targetSheetMissing(sheetName: edit.targetSheet)
            }
        }

        // Baseline Sample identity for every batch carrying an Existing
        // field edit or planned enrichment, read from the registry *before*
        // any mutation — the read-contract check after write must prove
        // growth-field edits never change which Samples a Batch resolves to
        // (spec §9).
        var baselineSampleKeysByBatch: [String: Set<String>] = [:]
        if !allEdits.isEmpty {
            let settings = LibrarySettings(
                rootPath: nil, rootBookmarkData: nil, registryInternalPath: nil,
                registrySourcePath: registryURL.path, backupPath: nil, backupLastSyncedAt: nil,
                allowedBatchPrefixes: [], lastRefreshAt: nil
            )
            let parsed = try LibraryRegistryParser(ruleProvider: ruleProvider).parse(xlsxURL: registryURL, settings: settings)
            for batchId in Set(allEdits.map(\.batchId)) {
                let batch = Self.matchingBatch(batchId: batchId, in: parsed.index.batches)
                baselineSampleKeysByBatch[batchId] = Set(batch?.sampleKeys ?? [])
            }
        }

        // `.enrichExisting` items never carry their own append/fill write —
        // their cells are written via `allEdits` below, exactly like a
        // manual Existing field edit — so they are excluded from both the
        // append/fill read-contract check (`readContractItems`) and this
        // per-item write grouping's meaningful cases.
        let readContractItems = selectedItems.filter { if case .enrichExisting = $0.action { return false }; return true }
        let itemsBySheet = Dictionary(grouping: selectedItems, by: { $0.targetSheetHint! })
        let editsBySheet = Dictionary(grouping: allEdits, by: \.targetSheet)
        let sheetNamesInvolved = Set(itemsBySheet.keys).union(editsBySheet.keys)

        let workDir = try XLSXWorkbookKit.prepareWorkingDirectory(for: registryURL)
        defer { try? fileManager.removeItem(at: workDir) }

        let workbook = try XLSXWorkbookKit.loadWorkbook(in: workDir)
        var touchedRefsBySheet: [String: Set<String>] = [:]
        var expectedValuesBySheet: [String: [String: String]] = [:]
        var beforeSnapshotBySheet: [String: [String: CellSnapshot]] = [:]
        var sheetPathByName: [String: String] = [:]

        for sheetName in sheetNamesInvolved {
            let sheetPath = try XLSXWorkbookKit.worksheetPath(named: sheetName, workbook: workbook)
            sheetPathByName[sheetName] = sheetPath
            var doc = try XLSXWorkbookKit.loadXML(at: workDir.appending(path: sheetPath))

            beforeSnapshotBySheet[sheetName] = Self.snapshotSheet(doc)

            let headerMap = XLSXWorkbookKit.headerColumnMap(in: doc, sharedStrings: workbook.sharedStrings)
            var touchedRefs: Set<String> = []
            var expectedValues: [String: String] = [:]

            for item in itemsBySheet[sheetName] ?? [] {
                switch item.action {
                case let .fillReservedRow(_, rowNumber):
                    try Self.fillReservedRow(
                        item: item, rowNumber: rowNumber, doc: &doc, headerMap: headerMap,
                        sharedStrings: workbook.sharedStrings,
                        touchedRefs: &touchedRefs, expectedValues: &expectedValues
                    )
                case .appendNewRow:
                    try Self.appendRow(
                        item: item, doc: &doc, headerMap: headerMap,
                        sharedStrings: workbook.sharedStrings,
                        touchedRefs: &touchedRefs, expectedValues: &expectedValues
                    )
                case .enrichExisting:
                    break
                case .skipExisting, .blocked:
                    throw RegistryGrowthMutationError.itemNotExecutable(batchId: item.batchId, action: String(describing: item.action))
                }
            }

            for edit in editsBySheet[sheetName] ?? [] {
                try Self.applyExistingFieldEdit(
                    edit: edit, doc: &doc, headerMap: headerMap, sharedStrings: workbook.sharedStrings,
                    touchedRefs: &touchedRefs, expectedValues: &expectedValues
                )
            }

            touchedRefsBySheet[sheetName] = touchedRefs
            expectedValuesBySheet[sheetName] = expectedValues
            try XLSXWorkbookKit.saveXML(doc, to: workDir.appending(path: sheetPath))
        }

        try XLSXWorkbookKit.saveWorkbook(workbook, in: workDir)

        let backupURL: URL
        do {
            backupURL = try XLSXWorkbookKit.commitTransaction(
                workDir: workDir, sourceURL: registryURL, expectedSourceFingerprint: currentFingerprint
            ) { candidateURL in
                try Self.validateCandidate(
                    candidateURL: candidateURL,
                    expectedSheetNames: liveSheetNames,
                    sheetPathByName: sheetPathByName,
                    beforeSnapshotBySheet: beforeSnapshotBySheet,
                    touchedRefsBySheet: touchedRefsBySheet,
                    expectedValuesBySheet: expectedValuesBySheet
                )
                // Obsidian→Registry success invariant (spec): the candidate must
                // already be a valid input to Registry→Library — via the real
                // `LibraryRegistryParser`, never a duplicated parsing/comparison
                // implementation — before it is allowed to become the real
                // Registry. A candidate that fails this never gets to
                // `backup`/`replaceItemAt` below (see `commitTransaction`).
                let violations = try self.validateLibraryReadContract(xlsxURL: candidateURL, appliedItems: readContractItems)
                guard violations.isEmpty else {
                    throw RegistryGrowthMutationError.candidateLibraryContractFailed(violations.joined(separator: " | "))
                }
                let editViolations = try self.validateExistingFieldEditsReadContract(
                    xlsxURL: candidateURL, edits: allEdits, baselineSampleKeysByBatch: baselineSampleKeysByBatch
                )
                guard editViolations.isEmpty else {
                    throw RegistryGrowthMutationError.candidateLibraryContractFailed(editViolations.joined(separator: " | "))
                }
            }
        } catch let XLSXWorkbookKitError.staleFingerprint(expected, current) {
            // Same conflict path the top-of-`apply` TOCTOU guard uses (spec
            // §3) — this is that same race, just caught at the last
            // possible moment instead of the first.
            throw RegistryGrowthMutationError.staleFingerprint(planFingerprint: expected, currentFingerprint: current)
        }

        try postApplyValidate(
            appliedItems: readContractItems, existingFieldEdits: allEdits,
            baselineSampleKeysByBatch: baselineSampleKeysByBatch, registryURL: registryURL, backupPath: backupURL.path
        )

        return RegistryGrowthApplyResult(
            appliedBatchIds: readContractItems.map(\.batchId),
            backupPath: backupURL.path,
            existingFieldEditBatchIds: Array(Set(validatedEdits.map(\.batchId))).sorted(),
            enrichedBatchIds: Array(Set(validatedEnrichmentEdits.map(\.batchId))).sorted()
        )
    }

    // MARK: - Row mutation

    private static func fillReservedRow(
        item: RegistryGrowthImportItem,
        rowNumber: Int,
        doc: inout XMLDocument,
        headerMap: [String: String],
        sharedStrings: [String],
        touchedRefs: inout Set<String>,
        expectedValues: inout [String: String]
    ) throws {
        guard let batchIdHeader = RegistryGrowthFieldMapping.header(for: .batchId, availableHeaders: Set(headerMap.keys)),
              let idColumn = headerMap[batchIdHeader] else {
            throw RegistryGrowthMutationError.rowValidationFailed(batchId: item.batchId, reason: "编号 column not found on target sheet.")
        }
        // Verify identity before writing anything — never rewrite/guess a
        // mismatched id (spec §14: "编号本身不需要重写，除非验证一致"). A
        // reserved cell may already be a composite of peer human
        // identifiers (e.g. "PN111/SRO2"); the incoming batch id only needs
        // to be one of them, per the same `RegistryIdentifierCell`/
        // `RegistryBatchIdentity` grammar `applyExistingFieldEdit` uses —
        // never a raw string compare, and never rewritten either way.
        let rowElements = XLSXWorkbookKit.dataRows(in: doc).filter { XLSXWorkbookKit.rowNumber(of: $0) == rowNumber }
        guard let rowElement = rowElements.first else {
            throw RegistryGrowthMutationError.rowValidationFailed(batchId: item.batchId, reason: "Reserved row \(rowNumber) not found at apply time.")
        }
        let existingId = XLSXWorkbookKit.rowValueMap(row: rowElement, headerMap: [batchIdHeader: idColumn], sharedStrings: sharedStrings)[batchIdHeader] ?? ""
        let parsedCell = RegistryIdentifierCell.parse(existingId)
        guard let incoming = RegistryBatchIdentity.parse(item.batchId),
              parsedCell.identifiers.contains(where: { $0.series == incoming.series && $0.number == incoming.number }) else {
            throw RegistryGrowthMutationError.rowValidationFailed(batchId: item.batchId, reason: "Reserved row \(rowNumber)'s 编号 no longer matches the planned batch id.")
        }

        for (header, value) in item.columnValues where header != batchIdHeader {
            guard let column = headerMap[header] else { continue }
            XLSXWorkbookKit.setCellValue(doc: &doc, row: rowNumber, column: column, value: value)
            let ref = "\(column)\(rowNumber)"
            touchedRefs.insert(ref)
            expectedValues[ref] = value
        }
    }

    /// Writes ONE user-confirmed Existing field edit (Phase 5C) — touches
    /// exactly one cell, never the 编号 cell (already guarded by `apply`
    /// before this is reached). Row identity is re-verified via the same
    /// `HumanIdentifier` grammar the planner uses for exact-row matching
    /// (`RegistryIdentifierCell.parse` + `RegistryBatchIdentity.parse`) —
    /// never a raw `cell == batchId` string compare — so a composite cell
    /// like `"PN110/SRO1"` is still correctly matched by an edit whose
    /// `batchId` is `"PN110"` or `"SRO1"` (spec §7.7). The live cell value
    /// is re-read and compared against `edit.originalRegistryValue` — the
    /// per-cell TOCTOU guard (spec §7.8) — even though `apply` already
    /// checked this against the plan's own snapshot; the row could have
    /// been rewritten by an earlier item/edit in the same transaction only
    /// if they collided, which they never do (Existing edits only ever
    /// target rows that already had real data, never a row an append/fill
    /// in the same call also targets).
    private static func applyExistingFieldEdit(
        edit: RegistryGrowthExistingFieldEdit,
        doc: inout XMLDocument,
        headerMap: [String: String],
        sharedStrings: [String],
        touchedRefs: inout Set<String>,
        expectedValues: inout [String: String]
    ) throws {
        guard let batchIdHeader = RegistryGrowthFieldMapping.header(for: .batchId, availableHeaders: Set(headerMap.keys)),
              let idColumn = headerMap[batchIdHeader] else {
            throw RegistryGrowthMutationError.rowValidationFailed(batchId: edit.batchId, reason: "编号 column not found on target sheet.")
        }
        guard edit.columnHeader != batchIdHeader else {
            throw RegistryGrowthMutationError.rowValidationFailed(batchId: edit.batchId, reason: "编号 may not be edited through the Existing reconciliation editor.")
        }
        guard let column = headerMap[edit.columnHeader] else {
            throw RegistryGrowthMutationError.rowValidationFailed(batchId: edit.batchId, reason: "\(edit.columnHeader) column not found on target sheet.")
        }

        let rowElements = XLSXWorkbookKit.dataRows(in: doc).filter { XLSXWorkbookKit.rowNumber(of: $0) == edit.rowNumber }
        guard let rowElement = rowElements.first else {
            throw RegistryGrowthMutationError.rowValidationFailed(batchId: edit.batchId, reason: "Existing row \(edit.rowNumber) not found at apply time.")
        }

        let currentIdCell = XLSXWorkbookKit.rowValueMap(row: rowElement, headerMap: [batchIdHeader: idColumn], sharedStrings: sharedStrings)[batchIdHeader] ?? ""
        let parsedCell = RegistryIdentifierCell.parse(currentIdCell)
        guard let incoming = RegistryBatchIdentity.parse(edit.batchId),
              parsedCell.identifiers.contains(where: { $0.series == incoming.series && $0.number == incoming.number }) else {
            throw RegistryGrowthMutationError.rowValidationFailed(batchId: edit.batchId, reason: "Existing row \(edit.rowNumber)'s 编号 no longer names the planned batch id.")
        }

        // `rowValueMap` omits a header entry entirely for a blank cell
        // (`nil`, never `""`) — PR #169 repair pass 5's blank-Registry
        // enrichment plans `originalRegistryValue: ""` for exactly that
        // case, so this TOCTOU guard must treat "no cell" and `""` as the
        // same original state rather than always failing a legitimately
        // still-blank cell.
        let currentValue = XLSXWorkbookKit.rowValueMap(row: rowElement, headerMap: [edit.columnHeader: column], sharedStrings: sharedStrings)[edit.columnHeader] ?? ""
        guard currentValue == edit.originalRegistryValue else {
            throw RegistryGrowthMutationError.rowValidationFailed(batchId: edit.batchId, reason: "Existing row \(edit.rowNumber)'s \(edit.columnHeader) cell no longer matches the planned original Registry value.")
        }

        XLSXWorkbookKit.setCellValue(doc: &doc, row: edit.rowNumber, column: column, value: edit.finalValue)
        let ref = "\(column)\(edit.rowNumber)"
        touchedRefs.insert(ref)
        expectedValues[ref] = edit.finalValue
    }

    private static func appendRow(
        item: RegistryGrowthImportItem,
        doc: inout XMLDocument,
        headerMap: [String: String],
        sharedStrings: [String],
        touchedRefs: inout Set<String>,
        expectedValues: inout [String: String]
    ) throws {
        let existingRows = XLSXWorkbookKit.dataRows(in: doc)
        guard let batchIdHeader = RegistryGrowthFieldMapping.header(for: .batchId, availableHeaders: Set(headerMap.keys)),
              let idColumn = headerMap[batchIdHeader] else {
            throw RegistryGrowthMutationError.rowValidationFailed(batchId: item.batchId, reason: "编号 column not found on target sheet.")
        }

        // Nearest existing *normal* data row (id present, and at least one
        // other mapped growth column non-empty) becomes the style template.
        // Never the row's actual values — only its per-cell/per-row style
        // structure is copied (spec §13).
        let candidateFields = RegistryGrowthFieldMapping.Field.allCases.filter { $0 != .batchId }
        let candidateColumns = candidateFields.compactMap { field -> String? in
            guard let header = RegistryGrowthFieldMapping.header(for: field, availableHeaders: Set(headerMap.keys)) else { return nil }
            return headerMap[header]
        }
        let candidateColumnHeaderMap = Dictionary(uniqueKeysWithValues: candidateColumns.map { ($0, $0) })
        let templateRow = existingRows
            .filter { row in
                let idValue = XLSXWorkbookKit.rowValueMap(row: row, headerMap: [batchIdHeader: idColumn], sharedStrings: sharedStrings)[batchIdHeader]
                guard XLSXWorkbookKit.nonEmpty(idValue) != nil else { return false }
                let values = XLSXWorkbookKit.rowValueMap(row: row, headerMap: candidateColumnHeaderMap, sharedStrings: sharedStrings)
                return candidateColumns.contains { column in XLSXWorkbookKit.nonEmpty(values[column]) != nil }
            }
            .max { (a, b) in (XLSXWorkbookKit.rowNumber(of: a) ?? 0) < (XLSXWorkbookKit.rowNumber(of: b) ?? 0) }

        let maxRow = existingRows.compactMap { XLSXWorkbookKit.rowNumber(of: $0) }.max() ?? 1
        let nextRow = maxRow + 1

        if let templateRow {
            XLSXWorkbookKit.setRowStyle(doc: &doc, row: nextRow, style: XLSXWorkbookKit.rowStyleAttribute(row: templateRow))
            let templateColumns = (templateRow.children ?? []).compactMap { child -> String? in
                guard let el = child as? XMLElement, el.name == "c", let ref = el.attribute(forName: "r")?.stringValue else { return nil }
                return XLSXWorkbookKit.columnPart(of: ref)
            }
            for column in templateColumns {
                let style = XLSXWorkbookKit.cellStyleAttribute(row: templateRow, column: column)
                XLSXWorkbookKit.setCellStyle(doc: &doc, row: nextRow, column: column, style: style)
            }
        }

        for (header, value) in item.columnValues {
            guard let column = headerMap[header] else { continue }
            XLSXWorkbookKit.setCellValue(doc: &doc, row: nextRow, column: column, value: value)
            let ref = "\(column)\(nextRow)"
            touchedRefs.insert(ref)
            expectedValues[ref] = value
        }
    }

    // MARK: - Candidate validation (spec §17)

    struct CellSnapshot: Equatable {
        var value: String?
        var style: String?
    }

    private static func snapshotSheet(_ doc: XMLDocument) -> [String: CellSnapshot] {
        var snapshot: [String: CellSnapshot] = [:]
        let allRows = (try? doc.nodes(forXPath: "//*[local-name()='sheetData']/*[local-name()='row']"))?.compactMap { $0 as? XMLElement } ?? []
        for row in allRows {
            for case let cell as XMLElement in (row.children ?? []) where cell.name == "c" {
                guard let ref = cell.attribute(forName: "r")?.stringValue else { continue }
                // Note: no sharedStrings available for a standalone worksheet
                // doc snapshot; inlineStr/numeric cells still compare fine,
                // and every write in this file always produces inlineStr —
                // a pre-existing shared-string cell that is *not* touched
                // is compared by its raw shared-string index, which is
                // stable across the untouched candidate too.
                let value = XLSXWorkbookKit.readCellValue(cell: cell, sharedStrings: [])
                    ?? (try? cell.nodes(forXPath: "./*[local-name()='v']").first as? XMLElement)?.stringValue
                let style = cell.attribute(forName: "s")?.stringValue
                snapshot[ref] = CellSnapshot(value: value, style: style)
            }
        }
        return snapshot
    }

    private static func validateCandidate(
        candidateURL: URL,
        expectedSheetNames: [String],
        sheetPathByName: [String: String],
        beforeSnapshotBySheet: [String: [String: CellSnapshot]],
        touchedRefsBySheet: [String: Set<String>],
        expectedValuesBySheet: [String: [String: String]]
    ) throws {
        // 1. Archive/workbook must reparse cleanly.
        guard let file = XLSXFile(filepath: candidateURL.path) else {
            throw RegistryGrowthMutationError.candidateValidationFailed("Candidate is not a valid zip/xlsx archive.")
        }
        guard let workbook = try? file.parseWorkbooks().first else {
            throw RegistryGrowthMutationError.candidateValidationFailed("CoreXLSX could not reparse the candidate workbook.")
        }

        // 2. Sheet list/order unchanged, no unexpected new sheet.
        let candidateWorkDir = try XLSXWorkbookKit.prepareWorkingDirectory(for: candidateURL)
        defer { try? FileManager.default.removeItem(at: candidateWorkDir) }
        let candidateContext = try XLSXWorkbookKit.loadWorkbook(in: candidateWorkDir)
        let candidateSheetNames = try XLSXWorkbookKit.sheetNames(workbook: candidateContext)
        guard candidateSheetNames == expectedSheetNames else {
            throw RegistryGrowthMutationError.unexpectedSheetChange("Sheet list/order changed: expected \(expectedSheetNames), got \(candidateSheetNames).")
        }

        // 3. Per-sheet: expected planned cells equal expected values; every
        //    other cell (value + style) equal to the pre-mutation snapshot.
        for (sheetName, sheetPath) in sheetPathByName {
            let doc = try XLSXWorkbookKit.loadXML(at: candidateWorkDir.appending(path: sheetPath))
            let afterSnapshot = snapshotSheet(doc)
            let before = beforeSnapshotBySheet[sheetName] ?? [:]
            let touched = touchedRefsBySheet[sheetName] ?? []
            let expected = expectedValuesBySheet[sheetName] ?? [:]

            for (ref, expectedValue) in expected {
                guard afterSnapshot[ref]?.value == expectedValue else {
                    throw RegistryGrowthMutationError.candidateValidationFailed("Cell \(ref) on sheet \(sheetName) does not equal the planned value.")
                }
            }

            for (ref, beforeCell) in before where !touched.contains(ref) {
                guard afterSnapshot[ref] == beforeCell else {
                    throw RegistryGrowthMutationError.unexpectedSheetChange("Unrelated cell \(ref) on sheet \(sheetName) changed value or style unexpectedly.")
                }
            }
        }
        _ = workbook
    }

    // MARK: - Library read-contract validation (shared pre-replace/post-replace)

    /// The Obsidian→Registry success invariant: the committed Registry must
    /// be a valid input to the existing Registry→Library parser
    /// (`LibraryRegistryParser` — never a second/duplicated parsing
    /// implementation) and must produce, for every applied item, exactly the
    /// expected Batch/Sample identity:
    ///   - the Batch is readable at all (a Batch can parse even when its
    ///     substrate fails to produce a Sample, so Batch presence alone is
    ///     not sufficient evidence — Phase 5A review blocker #3),
    ///   - the Batch landed on its expected target sheet, where the item has
    ///     one, and
    ///   - the Batch's parsed Sample keys are exactly (set equality, order
    ///     irrelevant) `item.expectedSampleKeys` — neither missing a key nor
    ///     carrying an extra one for the same batch.
    /// Called identically on the *candidate* file before the atomic replace
    /// and on the real Registry after it (`postApplyValidate` below) — one
    /// implementation, two call sites, per the invariant's own wording.
    private func validateLibraryReadContract(xlsxURL: URL, appliedItems: [RegistryGrowthImportItem]) throws -> [String] {
        let settings = LibrarySettings(
            rootPath: nil, rootBookmarkData: nil, registryInternalPath: nil,
            registrySourcePath: xlsxURL.path, backupPath: nil, backupLastSyncedAt: nil,
            allowedBatchPrefixes: [], lastRefreshAt: nil
        )
        let parsed = try LibraryRegistryParser(ruleProvider: ruleProvider).parse(xlsxURL: xlsxURL, settings: settings)
        let samplesByKey = Dictionary(uniqueKeysWithValues: parsed.index.samples.map { ($0.id, $0) })

        var messages: [String] = []
        for item in appliedItems {
            // `LibraryRegistryParser` keys a Batch by the raw, unsplit "编号"
            // cell text (e.g. "PN111/SRO2" for a reserved composite row) —
            // it never decomposes that cell itself. An exact `item.batchId`
            // lookup would therefore always miss a composite row, so this
            // uses the same identity-aware match `applyExistingFieldEdit`/
            // `validateExistingFieldEditsReadContract` already use — never a
            // second identity grammar.
            guard let batch = Self.matchingBatch(batchId: item.batchId, in: parsed.index.batches) else {
                messages.append("Batch \(item.batchId) not readable by Registry → Library parser.")
                continue
            }

            if let targetSheet = item.targetSheetHint, batch.sheetName != targetSheet {
                messages.append("Batch \(item.batchId) parsed onto sheet \"\(batch.sheetName)\", expected target sheet \"\(targetSheet)\".")
            }

            // `item.expectedSampleKeys` are computed by the planner from the
            // *incoming* human identifier (e.g. "PN111"), while the parsed
            // Batch's real `sampleKeys` embed whatever raw "编号" cell text
            // is actually on the row (e.g. "PN111/SRO2" for a reserved
            // composite row) — a different, but equally valid, peer human
            // identifier for the same physical object. A literal string-set
            // comparison would therefore falsely fail a genuine reserved
            // composite row. Compare by *substrate identity* instead — the
            // material/orientation/processing signature each key already
            // encodes via `SampleSemanticDescriptor` — which is exactly the
            // physical-Sample cardinality/identity this contract must prove,
            // without selecting either human identifier as canonical.
            let actualKeys = Set(batch.sampleKeys)
            let expectedKeys = Set(item.expectedSampleKeys)
            if actualKeys != expectedKeys {
                let actualSignatures = Set(actualKeys.compactMap(Self.substrateSignature))
                let expectedSignatures = Set(expectedKeys.compactMap(Self.substrateSignature))
                if actualSignatures != expectedSignatures || actualSignatures.count != actualKeys.count || expectedSignatures.count != expectedKeys.count {
                    var detail: [String] = []
                    let missing = expectedKeys.subtracting(actualKeys).sorted()
                    let unexpected = actualKeys.subtracting(expectedKeys).sorted()
                    if !missing.isEmpty { detail.append("missing \(missing.joined(separator: ", "))") }
                    if !unexpected.isEmpty { detail.append("unexpected \(unexpected.joined(separator: ", "))") }
                    messages.append("Batch \(item.batchId) Sample key set does not exactly match expected (\(detail.joined(separator: "; "))).")
                }
            }

            // Registry metadata round-trip: every header this item wrote must
            // read back identically through `LibraryBatch.metadata` — the
            // same row-level dict `LibraryRegistryParser.parse` builds via
            // `XLSXSheetValueReader.rowMetadata`, which projects *every*
            // non-empty header/value cell on the row (no header is excluded
            // from this projection by parser contract), so every key in
            // `item.columnValues` is expected to be present and equal — with
            // one deliberate exception: `item.columnValues` always carries
            // `item.batchId` under the 编号 header (spec §6's `setValue`),
            // but `fillReservedRow` (unlike `appendNewRow`) never actually
            // writes that cell (§14: 编号 is never rewritten). For a reserved
            // composite row the live cell legitimately reads back a
            // different peer human identifier (e.g. "PN111/SRO2" for
            // incoming "PN111") — already proven to name the same object by
            // `matchingBatch` above, so re-asserting literal string equality
            // here would falsely fail. 编号 identity is never this loop's
            // concern.
            let batchIdHeaders = Set(RegistryGrowthFieldMapping.confirmedHeaders[.batchId] ?? [])
            for (header, expectedValue) in item.columnValues where !batchIdHeaders.contains(header) {
                guard batch.metadata[header] == expectedValue else {
                    let actual = batch.metadata[header].map { "\"\($0)\"" } ?? "missing"
                    messages.append("Batch \(item.batchId) metadata[\"\(header)\"] = \(actual), expected \"\(expectedValue)\".")
                    continue
                }
            }

            // Sample metadata round-trip: `LibrarySample.metadata` is the
            // same row-level dict projected per-Sample rather than
            // per-Batch (see `LibraryRegistryParser.parse`), so it must carry
            // this item's written values too, for every canonical Sample the
            // item actually produced — iterated from the Batch's own real
            // `sampleKeys` (not `item.expectedSampleKeys`, which may embed a
            // different peer human identifier for a reserved composite row
            // and would then silently miss every lookup below).
            for sampleKey in batch.sampleKeys {
                guard let sample = samplesByKey[sampleKey] else { continue }
                for (header, expectedValue) in item.columnValues where !batchIdHeaders.contains(header) {
                    guard sample.metadata[header] == expectedValue else {
                        let actual = sample.metadata[header].map { "\"\($0)\"" } ?? "missing"
                        messages.append("Sample \(sampleKey) metadata[\"\(header)\"] = \(actual), expected \"\(expectedValue)\".")
                        continue
                    }
                }
            }
        }
        return messages
    }

    /// Same Registry → Library read-contract invariant as
    /// `validateLibraryReadContract`, applied to Existing field edits
    /// (Phase 5C) instead of new/filled rows: the edited Batch must still
    /// parse, its Sample key set must be exactly `baselineSampleKeysByBatch`
    /// — a growth-field edit must never make a Sample appear or disappear
    /// (spec §9) — and every edited header must read back its `finalValue`
    /// at both Batch and Sample level, the same row-level metadata
    /// projection `validateLibraryReadContract` already relies on. Called
    /// identically on the candidate before replace and on the real Registry
    /// after it, exactly like `validateLibraryReadContract`.
    private func validateExistingFieldEditsReadContract(
        xlsxURL: URL,
        edits: [RegistryGrowthExistingFieldEdit],
        baselineSampleKeysByBatch: [String: Set<String>]
    ) throws -> [String] {
        guard !edits.isEmpty else { return [] }
        let settings = LibrarySettings(
            rootPath: nil, rootBookmarkData: nil, registryInternalPath: nil,
            registrySourcePath: xlsxURL.path, backupPath: nil, backupLastSyncedAt: nil,
            allowedBatchPrefixes: [], lastRefreshAt: nil
        )
        let parsed = try LibraryRegistryParser(ruleProvider: ruleProvider).parse(xlsxURL: xlsxURL, settings: settings)
        let samplesByKey = Dictionary(uniqueKeysWithValues: parsed.index.samples.map { ($0.id, $0) })

        var messages: [String] = []
        let editsByBatch = Dictionary(grouping: edits, by: \.batchId)
        for (batchId, batchEdits) in editsByBatch {
            // `LibraryRegistryParser` keys a Batch by its raw, unsplit
            // "编号" cell text — it does not itself decompose a composite
            // cell like `"PN110/SRO1"` into per-identifier entries (that
            // splitting lives only in `RegistryIdentifierCell`/
            // `RegistryGrowthImportPlanner`'s own row scan). An exact
            // `edit.batchId` lookup would therefore always miss a composite
            // row, so this falls back to the same identity-aware match
            // `applyExistingFieldEdit` already used to find/verify the row
            // before writing (spec §7.7) — never a second identity grammar.
            guard let batch = Self.matchingBatch(batchId: batchId, in: parsed.index.batches) else {
                messages.append("Batch \(batchId) not readable by Registry → Library parser after Existing field edit.")
                continue
            }

            let actualKeys = Set(batch.sampleKeys)
            if let baseline = baselineSampleKeysByBatch[batchId], actualKeys != baseline {
                messages.append("Batch \(batchId) Sample key set changed unexpectedly after an Existing field edit (expected \(baseline.sorted()), got \(actualKeys.sorted())).")
            }

            for edit in batchEdits {
                guard batch.metadata[edit.columnHeader] == edit.finalValue else {
                    let actual = batch.metadata[edit.columnHeader].map { "\"\($0)\"" } ?? "missing"
                    messages.append("Batch \(batchId) metadata[\"\(edit.columnHeader)\"] = \(actual), expected \"\(edit.finalValue)\" after Existing field edit.")
                    continue
                }
                for sampleKey in batch.sampleKeys {
                    guard let sample = samplesByKey[sampleKey] else { continue }
                    guard sample.metadata[edit.columnHeader] == edit.finalValue else {
                        let actual = sample.metadata[edit.columnHeader].map { "\"\($0)\"" } ?? "missing"
                        messages.append("Sample \(sampleKey) metadata[\"\(edit.columnHeader)\"] = \(actual), expected \"\(edit.finalValue)\" after Existing field edit.")
                        continue
                    }
                }
            }
        }
        return messages
    }

    // MARK: - Post-replace validation (spec §18)

    /// Re-runs `validateLibraryReadContract`/`validateExistingFieldEditsReadContract`
    /// against the real, now-replaced Registry file — the candidate already
    /// passed the identical checks before replace (see `apply` above), but
    /// the real file is re-verified independently rather than assumed
    /// identical to the candidate.
    private func postApplyValidate(
        appliedItems: [RegistryGrowthImportItem],
        existingFieldEdits: [RegistryGrowthExistingFieldEdit],
        baselineSampleKeysByBatch: [String: Set<String>],
        registryURL: URL,
        backupPath: String
    ) throws {
        do {
            let violations = try validateLibraryReadContract(xlsxURL: registryURL, appliedItems: appliedItems)
            let editViolations = try validateExistingFieldEditsReadContract(
                xlsxURL: registryURL, edits: existingFieldEdits, baselineSampleKeysByBatch: baselineSampleKeysByBatch
            )
            let allViolations = violations + editViolations
            guard allViolations.isEmpty else {
                throw RegistryGrowthMutationError.postApplyValidationFailed(allViolations.joined(separator: " | "), backupPath: backupPath)
            }
        } catch let error as RegistryGrowthMutationError {
            throw error
        } catch {
            throw RegistryGrowthMutationError.postApplyValidationFailed(String(describing: error), backupPath: backupPath)
        }
    }

    /// Finds the `LibraryBatch` naming human identifier `batchId`, exact-id
    /// first and falling back to the same composite-cell identity match
    /// (`RegistryIdentifierCell.parse` + `RegistryBatchIdentity.parse`)
    /// `applyExistingFieldEdit` uses at write time — never a raw substring/
    /// prefix search.
    /// A sampleKey's substrate identity — processing/material/orientation —
    /// with its batch (human-identifier) component dropped, via the same
    /// canonical descriptor grammar (`SampleSemanticDescriptor`) every
    /// sampleKey is already built from. Two sampleKeys differing only in
    /// which peer human identifier they embed as batch (e.g. "PN111" vs
    /// "PN111/SRO2") share this signature; nil if `sampleKey` isn't in the
    /// canonical 4-part form `SampleSemanticDescriptor.fromSampleKey` reads.
    private static func substrateSignature(fromSampleKey sampleKey: String) -> String? {
        guard let descriptor = SampleSemanticDescriptor.fromSampleKey(sampleKey) else { return nil }
        return [
            descriptor.processingTokens.sorted().joined(separator: "+"),
            descriptor.material ?? "UNKNOWN",
            descriptor.orientation ?? "UNKNOWN"
        ].joined(separator: "|")
    }

    private static func matchingBatch(batchId: String, in batches: [LibraryBatch]) -> LibraryBatch? {
        if let exact = batches.first(where: { $0.id == batchId }) { return exact }
        guard let incoming = RegistryBatchIdentity.parse(batchId) else { return nil }
        return batches.first { batch in
            RegistryIdentifierCell.parse(batch.id).identifiers.contains { $0.series == incoming.series && $0.number == incoming.number }
        }
    }

    private static func sheetNames(of url: URL) throws -> [String] {
        let workDir = try XLSXWorkbookKit.prepareWorkingDirectory(for: url)
        defer { try? FileManager.default.removeItem(at: workDir) }
        let workbook = try XLSXWorkbookKit.loadWorkbook(in: workDir)
        return try XLSXWorkbookKit.sheetNames(workbook: workbook)
    }
}
