import Foundation
import Testing
@testable import SpinLabApp

@MainActor
@Suite("V5.4.1 Library Registry Bootstrapper", .serialized, .rulesGlobalState)
struct V541LibraryRegistryBootstrapperTests {

    private func seedPartialRegistry(at url: URL) throws {
        try """
        {
          "version": 1,
          "registry": {
            "sampleHeaderAliases": ["user-sample"],
            "batchHeaderAliases": ["user-batch"],
            "substrateHeaderAliases": ["user-substrate"],
            "excludedSheetNames": ["user-sheet"],
            "sampleCellSeparators": "|",
            "numericKeyAliases": {
              "user-key": ["custom"]
            }
          }
        }
        """.data(using: .utf8)!.write(to: url)
    }

    @Test("an older library_import_rules.json gets the New Sample lists and keeps its other fields")
    func olderFileGetsListsAndKeepsOtherFields() throws {
        try withTempRulesBook(prefix: "SL-library-registry-partial") { paths, _ in
            try seedPartialRegistry(at: paths.libraryImportRulesURL)

            RulesBootstrapper.seedLibraryImportRulesIfNeeded(paths: paths)

            let data = try Data(contentsOf: paths.libraryImportRulesURL)
            let onDisk = try JSONDecoder().decode(LibraryRegistryFileDraft.self, from: data)
            // Fields of the removed spreadsheet import stay exactly as the user's file has them.
            let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let registry = try #require(json["registry"] as? [String: Any])
            #expect(registry["sampleHeaderAliases"] as? [String] == ["user-sample"])
            #expect(registry["excludedSheetNames"] as? [String] == ["user-sheet"])
            #expect(registry["sampleCellSeparators"] as? String == "|")
            #expect(registry["numericKeyAliases"] as? [String: [String]] == ["user-key": ["custom"]])
            // An older file without the new-sample option lists gets the bundled defaults.
            #expect(onDisk.registry.labOptions == ["E3-L4", "Tlab"])
            #expect(onDisk.registry.growthMaterialOptions == ["SRO", "LSMO", "LNO", "NCO", "STO", "NNO"])

            let backupFiles = try FileManager.default.contentsOfDirectory(
                atPath: paths.configDirectoryURL.path
            ).filter { $0.hasPrefix("library_import_rules_backup_") }
            #expect(!backupFiles.isEmpty)
        }
    }

    @Test("corrupt library_import_rules.json is left untouched")
    func corruptRegistryFileSkipsAutoRepair() throws {
        try withTempRulesBook(prefix: "SL-library-registry-corrupt") { paths, _ in
            try "not-json".data(using: .utf8)!.write(to: paths.libraryImportRulesURL)

            RulesBootstrapper.seedLibraryImportRulesIfNeeded(paths: paths)

            let onDisk = try Data(contentsOf: paths.libraryImportRulesURL)
            #expect(String(data: onDisk, encoding: .utf8) == "not-json")

            let backupFiles = try FileManager.default.contentsOfDirectory(
                atPath: paths.configDirectoryURL.path
            ).filter { $0.hasPrefix("library_import_rules_backup_") }
            #expect(backupFiles.isEmpty)
        }
    }
}
