import Foundation
import SpinLabCore
import SpinLabDomain

struct ConditionTransitionCount: Identifiable, Equatable {
    var id: String { "\(workflowID):\(quantity):\(detail)" }
    let workflowID: String
    let quantity: String
    let detail: String
    let fileCount: Int
}

struct SidecarConditionConversionSummary: Equatable {
    let totalSidecars: Int
    let willChangeCount: Int
    let unchangedCount: Int
    let corruptCount: Int
    let staleOverridesClearedCount: Int
    let staleOverrideSidecarCount: Int
    let preservedOverrideNoticeCount: Int
    let renamedQuantities: [ConditionTransitionCount]
    let valueChangedQuantities: [ConditionTransitionCount]
    let byDesignRetiredQuantities: [ConditionTransitionCount]
    let unexpectedLossQuantities: [ConditionTransitionCount]
    let unexpectedLossExamples: [String]
    let blockingReason: String?

    var hasUnexpectedLoss: Bool {
        !unexpectedLossQuantities.isEmpty
    }

    var needsUserConfirmation: Bool {
        blockingReason != nil || willChangeCount > 0 || hasUnexpectedLoss
    }
}

struct PendingConditionConversionPlan: Identifiable, Equatable {
    let id = UUID()
    let rootURL: URL
    let ruleSet: FilenameRuleSet
    let rulesConfigDirectoryURL: URL?
    let summary: SidecarConditionConversionSummary

    static func == (lhs: PendingConditionConversionPlan, rhs: PendingConditionConversionPlan) -> Bool {
        lhs.id == rhs.id
            && lhs.rootURL == rhs.rootURL
            && lhs.rulesConfigDirectoryURL == rhs.rulesConfigDirectoryURL
            && lhs.summary == rhs.summary
    }
}

extension SidecarConditionConversion {
    /// Verifies that Rules Book migration completed cleanly and `workflow.json` is at schema v4+
    /// before allowing any condition conversion or `measuring_condition.json` removal.
    func validateMigrationPreconditions() -> String? {
        if FileManager.default.fileExists(atPath: internalPaths.migrationFailedURL.path) {
            return "Rules Book migration failed previously; sidecar conversion is blocked until workflow.json is migrated."
        }
        if let configDir = rulesConfigDirectoryURL {
            guard let version = WorkflowRulesMigration.workflowSchemaVersion(in: configDir) else {
                return "User Rules Book workflow.json is missing or unreadable; sidecar conversion is blocked."
            }
            guard version >= 4 else {
                return "User Rules Book workflow.json is at version \(version) (requires v4+); sidecar conversion is blocked."
            }
        }
        if ruleSet.workflowDeclaredInputs.isEmpty {
            return "workflowDeclaredInputs is empty; sidecar conversion is blocked and measuring_condition.json is preserved."
        }
        return nil
    }

    /// Computes a read-only pre-conversion summary using the exact same evaluation logic and
    /// migrated user Rules Book. Returns `nil` if conversion has already completed.
    func previewSummary() throws -> SidecarConditionConversionSummary? {
        let fileManager = FileManager.default
        let resolver = LibraryPathResolver(libraryRootURL: rootURL)
        let completionURL = try resolver.absoluteURL(for: Self.completionRelativePath)
        guard !fileManager.fileExists(atPath: completionURL.path) else { return nil }

        if let blocker = validateMigrationPreconditions() {
            return SidecarConditionConversionSummary(
                totalSidecars: 0,
                willChangeCount: 0,
                unchangedCount: 0,
                corruptCount: 0,
                staleOverridesClearedCount: 0,
                staleOverrideSidecarCount: 0,
                preservedOverrideNoticeCount: 0,
                renamedQuantities: [],
                valueChangedQuantities: [],
                byDesignRetiredQuantities: [],
                unexpectedLossQuantities: [],
                unexpectedLossExamples: [],
                blockingReason: blocker
            )
        }

        let sidecars = try enumerateSidecarURLs()
        let doneURL = try resolver.absoluteURL(for: Self.convertedPathsRelativePath)
        let donePaths: Set<String>
        if fileManager.fileExists(atPath: doneURL.path) {
            donePaths = try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: doneURL))
        } else {
            donePaths = []
        }

        let recognizer = WorkflowInputRecognizer()
        let decoder = Self.makeDecoder()

        var willChangeCount = 0
        var unchangedCount = 0
        var corruptCount = 0
        var staleOverridesClearedCount = 0
        var staleOverrideSidecarCount = 0
        var preservedOverrideNoticeCount = 0

        struct BucketKey: Hashable {
            let workflowID: String
            let quantity: String
            let detail: String
        }
        var renamedCounts: [BucketKey: Int] = [:]
        var valueChangedCounts: [BucketKey: Int] = [:]
        var byDesignRetiredCounts: [BucketKey: Int] = [:]
        var unexpectedLossCounts: [BucketKey: Int] = [:]
        var unexpectedLossExamples: [String] = []

        for url in sidecars {
            let relPath = relativePath(of: url)
            if donePaths.contains(relPath) {
                unchangedCount += 1
                continue
            }
            let originalData: Data
            let sidecar: SpinLabFileSidecar
            do {
                originalData = try Data(contentsOf: url)
            } catch {
                AppLogger.shared.error(.library, "Sidecar condition preview failed to read sidecar", metadata: [
                    "path": relPath,
                    "reason": error.localizedDescription
                ])
                corruptCount += 1
                continue
            }
            do {
                sidecar = try decoder.decode(SpinLabFileSidecar.self, from: originalData)
            } catch {
                AppLogger.shared.error(.library, "Sidecar condition preview skipped undecodable sidecar", metadata: [
                    "path": relPath,
                    "reason": error.localizedDescription
                ])
                corruptCount += 1
                continue
            }

            let outcome = evaluate(sidecar: sidecar, sidecarURL: url, recognizer: recognizer)
            preservedOverrideNoticeCount += outcome.ambiguities.count
            if !outcome.clearedOverrideKeys.isEmpty {
                staleOverrideSidecarCount += 1
                staleOverridesClearedCount += outcome.clearedOverrideKeys.count
            }

            if outcome.didChange {
                willChangeCount += 1
            } else {
                unchangedCount += 1
            }

            let oldConditions = sidecar.ruleSnapshot.fields.conditions
            let newConditions = outcome.newSnapshotConditions
            let workflowID = sidecar.resolvedWorkflow
            let scopeLabel = workflowID.isEmpty ? "(unassigned)" : workflowID
            let declaredInputs = ruleSet.declaredInputs(forWorkflowID: workflowID)
            let declaredIDs = Set(declaredInputs.map(\.id))
            let isLVM = sidecar.sourceFilePath.lowercased().hasSuffix(".lvm")
                || url.lastPathComponent.lowercased().contains(".lvm.")

            for (key, oldVal) in oldConditions {
                if let newVal = newConditions[key] {
                    if newVal.value != oldVal.value {
                        let bk = BucketKey(workflowID: scopeLabel, quantity: key, detail: "updated value")
                        valueChangedCounts[bk, default: 0] += 1
                    }
                    continue
                }

                if key == "shift", newConditions["phiOffset"] != nil {
                    let bk = BucketKey(workflowID: scopeLabel, quantity: "shift → phiOffset", detail: "renamed per #407")
                    renamedCounts[bk, default: 0] += 1
                    continue
                }

                let targetKey = (key == "shift" && declaredIDs.contains("phiOffset")) ? "phiOffset" : key
                let matchingInputs = declaredInputs.filter { $0.id == targetKey }

                if matchingInputs.isEmpty {
                    let detail = workflowID.isEmpty
                        ? "unassigned workflow (retired per #407)"
                        : "not declared by \(workflowID) (read from file / retired per #407)"
                    let bk = BucketKey(workflowID: scopeLabel, quantity: key, detail: detail)
                    byDesignRetiredCounts[bk, default: 0] += 1
                } else if matchingInputs.allSatisfy({ $0.source == .instrumentLabel }) && !isLVM {
                    let bk = BucketKey(
                        workflowID: scopeLabel,
                        quantity: key,
                        detail: "LVM-only label; non-LVM file reads from data content (#407)"
                    )
                    byDesignRetiredCounts[bk, default: 0] += 1
                } else {
                    let bk = BucketKey(
                        workflowID: scopeLabel,
                        quantity: key,
                        detail: "declared by \(scopeLabel) but failed to recognize"
                    )
                    unexpectedLossCounts[bk, default: 0] += 1
                    if unexpectedLossExamples.count < 20 {
                        unexpectedLossExamples.append("\(relPath) (\(scopeLabel)): \(key)=\(oldVal.value)")
                    }
                }
            }
        }

        func sortedTransitions(_ dict: [BucketKey: Int]) -> [ConditionTransitionCount] {
            dict.map {
                ConditionTransitionCount(
                    workflowID: $0.key.workflowID,
                    quantity: $0.key.quantity,
                    detail: $0.key.detail,
                    fileCount: $0.value
                )
            }
            .sorted {
                if $0.fileCount != $1.fileCount { return $0.fileCount > $1.fileCount }
                if $0.workflowID != $1.workflowID { return $0.workflowID < $1.workflowID }
                return $0.quantity < $1.quantity
            }
        }

        return SidecarConditionConversionSummary(
            totalSidecars: sidecars.count,
            willChangeCount: willChangeCount,
            unchangedCount: unchangedCount,
            corruptCount: corruptCount,
            staleOverridesClearedCount: staleOverridesClearedCount,
            staleOverrideSidecarCount: staleOverrideSidecarCount,
            preservedOverrideNoticeCount: preservedOverrideNoticeCount,
            renamedQuantities: sortedTransitions(renamedCounts),
            valueChangedQuantities: sortedTransitions(valueChangedCounts),
            byDesignRetiredQuantities: sortedTransitions(byDesignRetiredCounts),
            unexpectedLossQuantities: sortedTransitions(unexpectedLossCounts),
            unexpectedLossExamples: unexpectedLossExamples,
            blockingReason: nil
        )
    }
}
