import Testing
import Foundation
@testable import SpinLabApp
@testable import SpinLabDomain

/// v5.5.8 Phase 3b — Sidecar storage stays as it was: older Sidecar JSON still decodes and
/// effective conditions still resolve overrides over rule values.
@Suite("v5.5.8 - Sidecar PhysicalQuantity bridge")
struct V558SidecarPhysicalQuantityTests {

    private func makeSidecar(conditions: [String: String], overrides: [String: String] = [:]) -> SpinLabFileSidecar {
        let ruleConditions = conditions.mapValues { SourcedValue(value: $0, source: "rule:test#0") }
        let overrideConditions = overrides.mapValues {
            ManualValueOverride(value: $0, reason: "test", at: .distantPast)
        }
        return SpinLabFileSidecar(
            workflow: "RT",
            workflowDisplayName: "RT",
            channels: [],
            sourceFilePath: "/tmp/test.dat",
            appliedAt: .distantPast,
            ruleSnapshot: SidecarRuleSnapshot(
                ruleSetVersion: 1,
                ruleSetFingerprint: "test",
                appliedAt: .distantPast,
                fields: SidecarRuleFields(sampleID: nil, conditions: ruleConditions, substrateTags: [])
            ),
            userOverrides: SidecarUserOverrides(conditions: overrideConditions)
        )
    }

    // MARK: E — existing Sidecar JSON still decodes unchanged

    @Test("E: pre-Phase-3b Sidecar JSON decodes unchanged")
    func existingSidecarJSONDecodesUnchanged() throws {
        let json = """
        {
          "version": 2,
          "workflow": "RT",
          "autoDetectedWorkflow": "RT",
          "workflowSource": "auto",
          "workflowDisplayName": "RT",
          "channels": [],
          "sourceFilePath": "/tmp/test.dat",
          "appliedAt": 0,
          "ruleSnapshot": {
            "ruleSetVersion": 1,
            "ruleSetFingerprint": "test",
            "appliedAt": 0,
            "fields": {
              "conditions": {
                "temperature": { "value": "300K", "source": "rule:test#0" },
                "current": { "value": "10mA", "source": "rule:test#1" },
                "shift": { "value": "shift", "source": "rule:test#2" }
              },
              "substrateTags": []
            }
          },
          "userOverrides": { "conditions": {} }
        }
        """
        let decoded = try JSONDecoder().decode(SpinLabFileSidecar.self, from: Data(json.utf8))
        #expect(decoded.ruleSnapshot.fields.conditions["temperature"]?.value == "300K")
        #expect(decoded.ruleSnapshot.fields.conditions["current"]?.value == "10mA")
        #expect(decoded.ruleSnapshot.fields.conditions["shift"]?.value == "shift")
        #expect(decoded.effectiveConditions["temperature"] == "300K")
    }

    // MARK: F — effectiveConditions output remains unchanged

    @Test("F: effectiveConditions is unaffected by the PhysicalQuantity bridge")
    func effectiveConditionsUnchanged() {
        let sidecar = makeSidecar(
            conditions: ["temperature": "300K", "current": "10mA", "shift": "shift"],
            overrides: ["temperature": "295K"]
        )
        #expect(sidecar.effectiveConditions["temperature"] == "295K")
        #expect(sidecar.effectiveConditions["current"] == "10mA")
        #expect(sidecar.effectiveConditions["shift"] == "shift")
        #expect(sidecar.effectiveConditions.count == 3)
    }

}
