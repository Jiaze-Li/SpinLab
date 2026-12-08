import Testing
import Foundation

// INV-11: ThreeOmegaIngestionContracts split — the UI tab enum lives in the 3ω State directory,
// domain contracts live in the 3ω Logic directory. Neither may cross into the other's directory.

@Suite("V5.1.14 Architecture Import Direction")
struct V5114ArchitectureImportDirectionTests {

    private static let projectRoot: URL = {
        // #filePath: .../Tests/SpinLabAppTests/V5114ArchitectureImportDirectionTests.swift
        let thisFile = URL(fileURLWithPath: #filePath)
        return thisFile
            .deletingLastPathComponent()  // SpinLabAppTests/
            .deletingLastPathComponent()  // Tests/
            .deletingLastPathComponent()  // project root
    }()

    // INV-11a: ThreeOmegaWorkbenchTab is defined in ThreeOmega/State
    @Test("INV-11a: ThreeOmegaWorkbenchTab is defined in ThreeOmega/State")
    func threeOmegaTabDefinedInState() throws {
        let dir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/State", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "enum ThreeOmegaWorkbenchTab", under: dir)
        #expect(!found.isEmpty,
                "ThreeOmegaWorkbenchTab must be defined in Workflows/ThreeOmega/State/ — found in: \(found)")
    }

    // INV-11b: ThreeOmegaWorkbenchTab is absent from ThreeOmega/Logic
    @Test("INV-11b: ThreeOmegaWorkbenchTab is absent from ThreeOmega/Logic")
    func threeOmegaTabAbsentFromLogic() throws {
        let dir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "enum ThreeOmegaWorkbenchTab", under: dir)
        #expect(found.isEmpty,
                "ThreeOmegaWorkbenchTab must not leak into Workflows/ThreeOmega/Logic/ — found in: \(found)")
    }

    // INV-11c: ThreeOmegaIngestionResult is defined in ThreeOmega/Logic
    @Test("INV-11c: ThreeOmegaIngestionResult is defined in ThreeOmega/Logic")
    func ingestionResultDefinedInLogic() throws {
        let dir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Workbench/Workflows/ThreeOmega/Logic", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "struct ThreeOmegaIngestionResult", under: dir)
        #expect(!found.isEmpty,
                "ThreeOmegaIngestionResult must be in Workflows/ThreeOmega/Logic/ — found in: \(found)")
    }

    // INV-11d: domain contract is NOT defined in the shell or in any workflow's State or UI
    @Test("INV-11d: ThreeOmegaIngestionResult is absent from the shell and workflow State/UI")
    func ingestionResultAbsentFromShellStateAndUI() throws {
        let workbench = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Workbench", isDirectory: true)
        let logicDirs = try workbenchLogicDirectories(projectRoot: Self.projectRoot).map(\.standardizedFileURL.path)
        let scanned = try ["Shell", "Workflows"]
            .flatMap { try requiredSwiftFiles(under: workbench.appendingPathComponent($0, isDirectory: true)) }
            .filter { file in
                file.path.contains("/Workbench/Shell/")
                    || !logicDirs.contains { file.standardizedFileURL.path.hasPrefix($0 + "/") }
            }

        let found = try scanned
            .filter { try String(contentsOf: $0, encoding: .utf8).contains("struct ThreeOmegaIngestionResult") }
            .map(\.lastPathComponent)
        #expect(found.isEmpty,
                "ThreeOmegaIngestionResult domain contract must not be in the shell or a State/UI directory — found in: \(found)")
    }

    // MARK: - INV-13: WorkflowKey single definition in Shared/Domain/Workflow/
    // WorkflowID was replaced by WorkflowKey; this invariant now locks WorkflowKey's location
    // and uniqueness and must not be reverted to check for WorkflowID.

    // INV-13a: WorkflowKey is defined in Shared/Domain/Workflow/
    @Test("INV-13a: WorkflowKey enum is defined in Shared/Domain/Workflow")
    func workflowKeyDefinedInDomain() throws {
        let domainDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Shared/Domain/Workflow", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "enum WorkflowKey:", under: domainDir)
        #expect(!found.isEmpty,
                "WorkflowKey must be defined in Sources/SpinLabApp/Shared/Domain/Workflow/ — found in: \(found)")
    }

    // INV-13b: WorkflowKey has no duplicate definition elsewhere in Sources
    @Test("INV-13b: WorkflowKey has exactly one definition across all Sources")
    func workflowKeyDefinedOnce() throws {
        let sourcesDir = Self.projectRoot
            .appendingPathComponent("Sources", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "enum WorkflowKey:", under: sourcesDir)
        #expect(found.count == 1,
                "WorkflowKey must be defined exactly once — found \(found.count) definition(s) in: \(found)")
    }

    // MARK: - INV-12: LibraryModels three-tier split

    // INV-12a: core domain types (LibrarySample, LibraryIndex) live in Library/Domain/
    @Test("INV-12a: LibrarySample domain entity is defined in Library/Domain")
    func librarySampleInDomain() throws {
        let domainDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Library/Domain", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "struct LibrarySample:", under: domainDir)
        #expect(!found.isEmpty,
                "LibrarySample must be in Sources/SpinLabApp/Library/Domain/ — found in: \(found)")
    }

    // INV-12b: UI projection types (LibraryPreview, LibraryRefreshReview) are NOT in Library/Domain/
    @Test("INV-12b: LibraryPreview UI projection is absent from Library/Domain")
    func libraryPreviewAbsentFromDomain() throws {
        let domainDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Library/Domain", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "struct LibraryPreview", under: domainDir)
        #expect(found.isEmpty,
                "LibraryPreview UI projection must not be in Library/Domain/ — found in: \(found)")
    }

    // INV-12c: UI projection types are not used by the Workbench logic layer
    @Test("INV-12c: Workbench Logic does not reference UI-only Library projections")
    func logicDoesNotUseLibraryProjections() throws {
        let logicDirs = try workbenchLogicDirectories(projectRoot: Self.projectRoot)

        let uiOnlyTypes = ["LibraryPreview", "LibraryPreviewBatchGroup", "LibraryRefreshReview",
                           "LibrarySyncBatchStatus", "LibraryDiff"]
        var violations: [String] = []

        for typeName in uiOnlyTypes {
            let found = try logicDirs.flatMap { try swiftFilesContaining(pattern: typeName, under: $0) }
            if !found.isEmpty {
                violations.append("\(typeName) found in: \(found)")
            }
        }

        #expect(violations.isEmpty,
                "Workbench Logic must not reference Library UI projections — violations: \(violations)")
    }

    // MARK: - INV-6: SpinLabFileSidecar lives in Shared/Domain/Sidecar (not Library/)

    // INV-6a: SpinLabFileSidecar is defined in Shared/Domain/Sidecar/
    @Test("INV-6a: SpinLabFileSidecar is defined in Shared/Domain/Sidecar")
    func sidecarInDomain() throws {
        let domainDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Shared/Domain/Sidecar", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "struct SpinLabFileSidecar:", under: domainDir)
        #expect(!found.isEmpty,
                "SpinLabFileSidecar must be in Sources/SpinLabApp/Shared/Domain/Sidecar/ — found in: \(found)")
    }

    // INV-6b: SpinLabFileSidecar is NOT defined in Library/
    @Test("INV-6b: SpinLabFileSidecar is absent from Library")
    func sidecarAbsentFromLibrary() throws {
        let libraryDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Library", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "struct SpinLabFileSidecar:", under: libraryDir)
        #expect(found.isEmpty,
                "SpinLabFileSidecar must not remain in Library/ — found in: \(found)")
    }

    // MARK: - INV-14: FilenameRuleSetSchema lives in Shared/Domain/Routing; compiled types stay in Import

    // INV-14a: FilenameRuleSetSchema enum is defined in Shared/Domain/Routing/
    @Test("INV-14a: FilenameRuleSetSchema is defined in Shared/Domain/Routing")
    func filenameRuleSchemaInDomain() throws {
        let domainDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Shared/Domain/Routing", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "enum FilenameRuleSetSchema", under: domainDir)
        #expect(!found.isEmpty,
                "FilenameRuleSetSchema must be in Sources/SpinLabApp/Shared/Domain/Routing/ — found in: \(found)")
    }

    // INV-14b: FilenameRuleSetSchema is NOT defined in Rules/Logic/
    @Test("INV-14b: FilenameRuleSetSchema is absent from Rules/Logic")
    func filenameRuleSchemaAbsentFromImport() throws {
        let importDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Rules/Logic", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "enum FilenameRuleSetSchema", under: importDir)
        #expect(found.isEmpty,
                "FilenameRuleSetSchema must not be defined in Rules/Logic/ — found in: \(found)")
    }

    // INV-14c: CompiledMatchSpec (compiled/runtime type) is NOT in Shared/Domain/Routing/
    @Test("INV-14c: CompiledMatchSpec compiled type is absent from Shared/Domain/Routing")
    func compiledMatchSpecAbsentFromDomain() throws {
        let domainDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Shared/Domain/Routing", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "struct CompiledMatchSpec", under: domainDir)
        #expect(found.isEmpty,
                "CompiledMatchSpec must not leak into Shared/Domain/Routing/ — found in: \(found)")
    }

    // INV-14d: FilenameRuleSet evaluator struct remains in Rules/Logic/
    @Test("INV-14d: FilenameRuleSet evaluator struct is defined in Rules/Logic")
    func filenameRuleSetEvaluatorInImport() throws {
        let importDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Rules/Logic", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "struct FilenameRuleSet:", under: importDir)
        #expect(!found.isEmpty,
                "FilenameRuleSet evaluator must remain in Sources/SpinLabApp/Rules/Logic/ — found in: \(found)")
    }

    // MARK: - INV-15: PhysicalQuantity domain types live only under Shared/Domain/PhysicalQuantity

    // INV-15a: PhysicalQuantityID is defined in Shared/Domain/PhysicalQuantity
    @Test("INV-15a: PhysicalQuantityID is defined in Shared/Domain/PhysicalQuantity")
    func physicalQuantityIDInDomain() throws {
        let domainDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Shared/Domain/PhysicalQuantity", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "enum PhysicalQuantityID", under: domainDir)
        #expect(!found.isEmpty,
                "PhysicalQuantityID must be defined in Sources/SpinLabApp/Shared/Domain/PhysicalQuantity/ — found in: \(found)")
    }

    // INV-15b: MagneticFieldUnit has exactly one definition, in Shared/Domain/PhysicalQuantity
    @Test("INV-15b: MagneticFieldUnit has exactly one definition, in Shared/Domain/PhysicalQuantity")
    func magneticFieldUnitDefinedOnceInDomain() throws {
        let sourcesDir = Self.projectRoot.appendingPathComponent("Sources", isDirectory: true)
        let domainDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Shared/Domain/PhysicalQuantity", isDirectory: true)

        let allDefinitions = try swiftFilesContaining(pattern: "enum MagneticFieldUnit", under: sourcesDir)
        #expect(allDefinitions.count == 1,
                "MagneticFieldUnit must be defined exactly once — found \(allDefinitions.count) definition(s) in: \(allDefinitions)")

        let domainDefinitions = try swiftFilesContaining(pattern: "enum MagneticFieldUnit", under: domainDir)
        #expect(!domainDefinitions.isEmpty,
                "MagneticFieldUnit's single definition must live in Sources/SpinLabApp/Shared/Domain/PhysicalQuantity/")
    }

    // INV-15c: WorkbenchMagneticFieldUnitConverter has exactly one definition, in Shared/Domain/PhysicalQuantity
    @Test("INV-15c: WorkbenchMagneticFieldUnitConverter has exactly one definition, in Shared/Domain/PhysicalQuantity")
    func magneticFieldConverterDefinedOnceInDomain() throws {
        let sourcesDir = Self.projectRoot.appendingPathComponent("Sources", isDirectory: true)
        let domainDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Shared/Domain/PhysicalQuantity", isDirectory: true)

        let allDefinitions = try swiftFilesContaining(pattern: "enum WorkbenchMagneticFieldUnitConverter", under: sourcesDir)
        #expect(allDefinitions.count == 1,
                "WorkbenchMagneticFieldUnitConverter must be defined exactly once — found \(allDefinitions.count) definition(s) in: \(allDefinitions)")

        let domainDefinitions = try swiftFilesContaining(pattern: "enum WorkbenchMagneticFieldUnitConverter", under: domainDir)
        #expect(!domainDefinitions.isEmpty,
                "WorkbenchMagneticFieldUnitConverter's single definition must live in Sources/SpinLabApp/Shared/Domain/PhysicalQuantity/")
    }

    // INV-15d: PhysicalQuantityID/PhysicalQuantityRegistry do not leak into Workbench/
    @Test("INV-15d: PhysicalQuantity domain types are absent from Workbench/Plot/Display")
    func physicalQuantityAbsentFromWorkbenchDisplay() throws {
        let displayDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Workbench/Plot/Display", isDirectory: true)

        let idFound = try swiftFilesContaining(pattern: "enum PhysicalQuantityID", under: displayDir)
        #expect(idFound.isEmpty,
                "PhysicalQuantityID must not be (re)defined under Workbench display — found in: \(idFound)")

        let registryFound = try swiftFilesContaining(pattern: "enum PhysicalQuantityRegistry", under: displayDir)
        #expect(registryFound.isEmpty,
                "PhysicalQuantityRegistry must not be (re)defined under Workbench display — found in: \(registryFound)")
    }

    // INV-15e: Shared/Domain/PhysicalQuantity does not depend on Workbench (no "Workbench" identifier
    // prefix referencing Workbench-only types such as WorkbenchPhysicalQuantity or
    // WorkbenchPlotDisplayVocabulary). WorkbenchMagneticFieldUnitConverter/
    // WorkbenchMagneticFieldDisplayPolicy are pre-existing type *names* carried over unchanged by
    // the move (not new Workbench dependencies), so they are explicitly allowed here.
    @Test("INV-15e: Shared/Domain/PhysicalQuantity does not reference Workbench-only display types")
    func domainPhysicalQuantityDoesNotDependOnWorkbench() throws {
        let domainDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Shared/Domain/PhysicalQuantity", isDirectory: true)

        let forbidden = ["WorkbenchPhysicalQuantity", "WorkbenchPlotDisplayVocabulary", "WorkbenchDisplayContext"]
        var violations: [String] = []
        for typeName in forbidden {
            let found = try swiftFilesContaining(pattern: typeName, under: domainDir)
            if !found.isEmpty {
                violations.append("\(typeName) found in: \(found)")
            }
        }
        #expect(violations.isEmpty,
                "Shared/Domain/PhysicalQuantity must not depend on Workbench display types — violations: \(violations)")
    }

    // MARK: - INV-16: Sidecar <-> PhysicalQuantity dependency direction (Phase 3b)

    // INV-16a: Shared/Domain/PhysicalQuantity does not depend on Shared/Domain/Sidecar
    @Test("INV-16a: Shared/Domain/PhysicalQuantity does not reference Sidecar types")
    func domainPhysicalQuantityDoesNotDependOnSidecar() throws {
        let domainDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Shared/Domain/PhysicalQuantity", isDirectory: true)

        let forbidden = ["SpinLabFileSidecar", "SourcedValue", "ManualValueOverride", "SidecarRuleFields"]
        var violations: [String] = []
        for typeName in forbidden {
            let found = try swiftFilesContaining(pattern: typeName, under: domainDir)
            if !found.isEmpty {
                violations.append("\(typeName) found in: \(found)")
            }
        }
        #expect(violations.isEmpty,
                "Shared/Domain/PhysicalQuantity must not depend on Sidecar — violations: \(violations)")
    }

    // INV-16b: Shared/Domain/PhysicalQuantity does not depend on Library
    @Test("INV-16b: Shared/Domain/PhysicalQuantity does not reference Library types")
    func domainPhysicalQuantityDoesNotDependOnLibrary() throws {
        let domainDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Shared/Domain/PhysicalQuantity", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "LibrarySample", under: domainDir)
        #expect(found.isEmpty,
                "Shared/Domain/PhysicalQuantity must not depend on Library — found in: \(found)")
    }

    // INV-16c: the canonical built-in condition -> PhysicalQuantity mapping exists only once
    @Test("INV-16c: SidecarPhysicalQuantityMapping has exactly one definition")
    func sidecarPhysicalQuantityMappingDefinedOnce() throws {
        let sourcesDir = Self.projectRoot.appendingPathComponent("Sources", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "enum SidecarPhysicalQuantityMapping", under: sourcesDir)
        #expect(found.count == 1,
                "SidecarPhysicalQuantityMapping must be defined exactly once — found \(found.count) definition(s) in: \(found)")
    }

    // INV-16d: SidecarPhysicalQuantityMapping is defined in Shared/Domain/Sidecar (may depend on
    // Shared/Domain/PhysicalQuantity — that dependency direction is allowed and expected)
    @Test("INV-16d: SidecarPhysicalQuantityMapping is defined in Shared/Domain/Sidecar")
    func sidecarPhysicalQuantityMappingInDomainSidecar() throws {
        let sidecarDir = Self.projectRoot
            .appendingPathComponent("Sources/SpinLabApp/Shared/Domain/Sidecar", isDirectory: true)

        let found = try swiftFilesContaining(pattern: "enum SidecarPhysicalQuantityMapping", under: sidecarDir)
        #expect(!found.isEmpty,
                "SidecarPhysicalQuantityMapping must be defined in Sources/SpinLabApp/Shared/Domain/Sidecar/ — found in: \(found)")
    }

    // MARK: - Helpers

    private func swiftFilesContaining(pattern: String, under dir: URL) throws -> [String] {
        try swiftFileNames(containing: pattern, under: dir)
    }
}
