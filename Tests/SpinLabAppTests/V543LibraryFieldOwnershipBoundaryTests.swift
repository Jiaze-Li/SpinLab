import Foundation
import Testing
@testable import SpinLabApp

/// Batch / Sample field ownership: a sample edit may change only fields confirmed as owned by one
/// sample. A field of the whole batch, an unknown field, and the substrate description of the whole
/// batch (e.g. `STO(110), STO(111)`) are rejected by `LibrarySampleEditService.apply` before any
/// changed sample is produced.
@Suite("V5.4.3 Library Field Ownership Boundary")
struct V543LibraryFieldOwnershipBoundaryTests {

    // MARK: - Fixtures

    private static func makeSample(
        id: String,
        batchId: String,
        substrateDisplay: String,
        metadata: [String: String],
        substrateTags: [String] = [],
        sourceSheetName: String = "Sheet1",
        sourceRowNumber: Int = 5
    ) -> LibrarySample {
        LibrarySample(
            id: id,
            displayName: "\(batchId) - \(substrateDisplay)",
            batchId: batchId,
            substrateRaw: substrateDisplay,
            substrateDisplay: substrateDisplay,
            substrateTokens: [],
            substrateTags: substrateTags,
            metadata: metadata,
            orderedMetadata: metadata.map { LibraryMetadataItem(key: $0.key, value: $0.value) },
            numericTags: [:],
            numericDisplay: [:],
            sourceSheetName: sourceSheetName,
            sourceRowNumber: sourceRowNumber,
            updatedAt: .now
        )
    }

    private static func draft(from sample: LibrarySample, changingMetadata key: String, to newValue: String) -> LibrarySampleEditDraft {
        var metadataValues = sample.orderedMetadata.map { LibraryEditableKeyValue(key: $0.key, value: $0.value) }
        if let index = metadataValues.firstIndex(where: { $0.key == key }) {
            metadataValues[index].value = newValue
        } else {
            metadataValues.append(LibraryEditableKeyValue(key: key, value: newValue))
        }
        return LibrarySampleEditDraft(
            sampleId: sample.id,
            batchId: sample.batchId,
            baseUpdatedAt: sample.updatedAt,
            substrateTagsText: sample.substrateTags.joined(separator: ", "),
            numericValues: [],
            metadataValues: metadataValues
        )
    }

    private static func rejectedKeys(from error: Error) -> [String]? {
        guard let editError = error as? LibrarySampleEditService.EditError,
              case let .fieldsNotSampleOwned(keys) = editError else {
            return nil
        }
        return keys
    }

    // MARK: - Confirmed Batch-owned growth fields are rejected

    @Test(
        "Layer 1 rejects Batch-owned growth-condition fields edited from a Sample; sibling Sample is unaffected",
        arguments: ["生长温度", "日期", "靶机距", "预打", "生长次数", "靶", "生长", "编号"]
    )
    func batchOwnedGrowthField_rejectedAtServiceLayer(fieldKey: String) throws {
        let sharedMetadata = [fieldKey: "original-value"]
        let sample110 = Self.makeSample(id: "PN109|o|STO|110", batchId: "PN109", substrateDisplay: "STO(110)", metadata: sharedMetadata)
        let sample111 = Self.makeSample(id: "PN109|o|STO|111", batchId: "PN109", substrateDisplay: "STO(111)", metadata: sharedMetadata)

        let service = LibrarySampleEditService()
        let editedDraft = Self.draft(from: sample110, changingMetadata: fieldKey, to: "changed-value")

        do {
            _ = try service.apply(draft: editedDraft, to: sample110)
            Issue.record("Expected .fieldsNotSampleOwned for field \(fieldKey)")
        } catch {
            #expect(Self.rejectedKeys(from: error) == [fieldKey])
        }

        // Sibling was never passed to apply() and remains untouched — no
        // shared-row write occurred, so it has nothing to pick up.
        #expect(sample111.metadata[fieldKey] == "original-value")
    }

    // MARK: - The raw substrate description is Batch composition, not Sample-owned — rejected

    @Test("Editing the raw substrate/衬底 field from one Sample (PN109 row = STO(110), STO(111)) is rejected; sibling Sample's identity/existence is unaffected")
    func rawSubstrateCellEdit_rejectedAtServiceLayer_siblingIdentityUnaffected() throws {
        // One raw substrate text describes the whole Batch's composition.
        let sharedMetadata = ["衬底": "STO(110), STO(111)"]
        let sample110 = Self.makeSample(id: "PN109|o|STO|110", batchId: "PN109", substrateDisplay: "STO(110)", metadata: sharedMetadata, sourceRowNumber: 5)
        let sample111 = Self.makeSample(id: "PN109|o|STO|111", batchId: "PN109", substrateDisplay: "STO(111)", metadata: sharedMetadata, sourceRowNumber: 5)

        let service = LibrarySampleEditService()
        let editedDraft = Self.draft(from: sample110, changingMetadata: "衬底", to: "STO(110)")

        do {
            _ = try service.apply(draft: editedDraft, to: sample110)
            Issue.record("Expected raw substrate cell edit to be rejected")
        } catch {
            #expect(Self.rejectedKeys(from: error) == ["衬底"])
        }

        // STO(111)'s row mapping and raw composition cell are untouched —
        // its identity/existence in the Batch is unaffected.
        #expect(sample111.metadata["衬底"] == "STO(110), STO(111)")
        #expect(sample111.sourceSheetName == sample110.sourceSheetName)
        #expect(sample111.sourceRowNumber == sample110.sourceRowNumber)
    }

    @Test("English/alternate-spelling substrate header aliases are also rejected")
    func substrateAliasVariants_rejected() throws {
        for key in ["substrate", "Substrate"] {
            let sample = Self.makeSample(id: "PN109|o|STO|110", batchId: "PN109", substrateDisplay: "STO(110)", metadata: [key: "STO(110), STO(111)"])
            let service = LibrarySampleEditService()
            let editedDraft = Self.draft(from: sample, changingMetadata: key, to: "STO(110)")
            #expect(throws: LibrarySampleEditService.EditError.self) {
                try service.apply(draft: editedDraft, to: sample)
            }
        }
    }

    // MARK: - Unknown metadata is rejected, not warned-and-allowed

    @Test("Editing an unclassified field (remark/备注) from a Sample is rejected, not silently written")
    func unknownField_rejectedAtServiceLayer() throws {
        let sample = Self.makeSample(id: "PN109|o|STO|110", batchId: "PN109", substrateDisplay: "STO(110)", metadata: ["备注": "old note"])
        let service = LibrarySampleEditService()
        let editedDraft = Self.draft(from: sample, changingMetadata: "备注", to: "new note")

        do {
            _ = try service.apply(draft: editedDraft, to: sample)
            Issue.record("Expected unclassified field 备注 to be rejected")
        } catch {
            #expect(Self.rejectedKeys(from: error) == ["备注"])
        }
    }

    // MARK: - Sample-local properties outside the metadata dict remain editable

    @Test("Sample-local substrateTags (not a metadata field) can still be edited normally")
    func sampleLocalSubstrateTags_stillEditable() throws {
        let sample = Self.makeSample(
            id: "PN109|o|STO|110", batchId: "PN109", substrateDisplay: "STO(110)",
            metadata: [:], substrateTags: ["old-tag"]
        )
        let service = LibrarySampleEditService()
        var draft = service.makeDraft(from: sample)
        draft.substrateTagsText = "new-tag, another-tag"

        let updated = try service.apply(draft: draft, to: sample)

        #expect(updated.substrateTags == ["new-tag", "another-tag"])
    }

    // MARK: - Rule book classification

    @Test("Default rule book classifies the confirmed real fields correctly")
    func defaultRuleBook_classification() {
        let ruleBook = LibraryFieldOwnershipRuleBook.shared

        let confirmedBatchOwned = ["编号", "日期", "生长温度", "靶机距", "氧压", "能量", "预打", "生长次数", "靶", "生长", "substrate", "衬底", "Substrate"]
        for key in confirmedBatchOwned {
            #expect(ruleBook.scope(for: key) == .batch, "\(key) should be classified .batch")
        }

        #expect(ruleBook.scope(for: "remark") == .unknown)
        #expect(ruleBook.scope(for: "备注") == .unknown)
        #expect(ruleBook.scope(for: "生长日期") == .unknown)
        #expect(ruleBook.scope(for: "some_never_seen_field") == .unknown)

        // No metadata field has confirmed Sample-owned evidence today.
        #expect(ruleBook.nonSampleOwnedKeys(among: confirmedBatchOwned + ["remark", "备注"]).sorted() == (confirmedBatchOwned + ["remark", "备注"]).sorted())
    }
}
