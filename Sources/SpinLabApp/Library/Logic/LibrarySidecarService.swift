import Foundation
import SpinLabCore
import SpinLabDomain

struct LibrarySidecarService {
    private let logger: any AppLogging
    let reader: any LibrarySidecarReaderCapability
    let writer: any LibrarySidecarWriterCapability

    init(
        logger: any AppLogging = AppLogger.shared,
        reader: (any LibrarySidecarReaderCapability)? = nil,
        writer: (any LibrarySidecarWriterCapability)? = nil
    ) {
        self.logger = logger
        self.reader = reader ?? LibrarySidecarReader()
        self.writer = writer ?? LibrarySidecarWriter()
    }

    // MARK: - Single sidecar load

    func loadSidecar(atPath path: String) -> SpinLabFileSidecar? {
        switch reader.loadSidecar(atPath: path) {
        case .success(let sidecar):
            return sidecar
        case .failure(let error):
            logger.error(.library, "Sidecar read or decode failed",
                         metadata: ["sidecarPath": path, "reason": String(describing: error)])
            return nil
        }
    }

    // MARK: - Condition override write-back

    func saveConditionOverride(sidecarPath: String, conditionId: String, value: String) throws {
        let url = URL(fileURLWithPath: sidecarPath)
        var sidecar = try reader.loadSidecar(at: url).get()
        if value == sidecar.ruleSnapshot.fields.conditions[conditionId]?.value {
            sidecar.userOverrides.conditions.removeValue(forKey: conditionId)
        } else {
            sidecar.userOverrides.conditions[conditionId] = ManualValueOverride(value: value, reason: "manual", at: Date())
        }
        try writer.saveSidecar(sidecar, at: url)
    }

    func removeConditionOverride(sidecarPath: String, conditionId: String) throws {
        let url = URL(fileURLWithPath: sidecarPath)
        var sidecar = try reader.loadSidecar(at: url).get()
        guard sidecar.userOverrides.conditions[conditionId] != nil else { return }
        sidecar.userOverrides.conditions.removeValue(forKey: conditionId)
        try writer.saveSidecar(sidecar, at: url)
    }

    // MARK: - Workflow override write-back

    func saveWorkflowOverride(sidecarPath: String, workflowOverride: String) throws {
        let url = URL(fileURLWithPath: sidecarPath)
        var sidecar = try reader.loadSidecar(at: url).get()
        let normalized = workflowOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return try clearWorkflowOverride(sidecarPath: sidecarPath)
        }
        sidecar.workflowOverride = normalized
        sidecar.workflowSource = .manual
        try writer.saveSidecar(sidecar, at: url)
    }

    func clearWorkflowOverride(sidecarPath: String) throws {
        let url = URL(fileURLWithPath: sidecarPath)
        var sidecar = try reader.loadSidecar(at: url).get()
        sidecar.workflowOverride = nil
        sidecar.workflowSource = .auto
        try writer.saveSidecar(sidecar, at: url)
    }
}
