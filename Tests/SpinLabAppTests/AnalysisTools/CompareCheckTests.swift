import Foundation
import Testing
@testable import SpinLabApp
@testable import SpinLabCore

@Suite("CompareCheck and Research publication", .rulesGlobalState)
struct CompareCheckTests {
    typealias T = ThreeOmegaReadOnlyAnalysisTests

    @Test("Valid compare result passes CompareCheck and publishes with all compared samples")
    func publishCompareResult() throws {
        let lab = AnalysisToolPublicationTests.Lab(world: try .make()); defer { lab.world.cleanup() }
        let uidA = lab.world.e.s.uidA
        let sampleA = try #require(lab.world.e.service.activeSample(uidA, rootURL: lab.world.e.root))
        let uidB = lab.world.e.s.uidB
        let store = LibraryStore()
        // Ensure sample B matches sample A's substrate.
        if var sampleB = lab.world.e.service.activeSample(uidB, rootURL: lab.world.e.root) {
            sampleB.substrateDisplay = sampleA.substrateDisplay
            sampleB.substrateRaw = sampleA.substrateRaw
            try store.writeSampleChecked(sampleB, to: store.v2SampleDirectoryURL(lab.world.e.root, sampleUID: uidB))
        }

        let dsA = try T().add(lab.world.e, device: "0deg", csv: ScreeningRunTests.thirdScaled(T.csv(salt: 1, temperature: "30"), by: 1.0), temperature: "30", sampleUID: uidA).dataset
        let dsB = try T().add(lab.world.e, device: "0deg", csv: ScreeningRunTests.thirdScaled(T.csv(salt: 2, temperature: "30"), by: 2.0), temperature: "30", sampleUID: uidB).dataset

        let analysis = try ThreeOmegaReadOnlyAnalysis.run(
            selection: .init(datasetIDs: [dsA, dsB]),
            rootURL: lab.world.e.root,
            service: lab.world.e.service
        )
        let sweepsA = analysis.sweeps.filter { $0.datasetID == dsA && $0.harmonic == 3 }
        let sweepsB = analysis.sweeps.filter { $0.datasetID == dsB && $0.harmonic == 3 }
        let valA = try #require(sweepsA.first?.raheHFEOhm)
        let valB = try #require(sweepsB.first?.raheHFEOhm)

        let report = try CompareTool.run(CompareInput(
            variable: "frontEnergy",
            variableUnit: "J/cm2",
            quantity: "R_AHE",
            quantityUnit: "Ω",
            harmonic: 3,
            method: "HFE",
            groups: [
                .init(label: "1.5 J/cm2", variableValue: 1.5, entries: [.init(sampleUID: uidA, sample: sampleA.displayName, device: "0deg", value: valA, source: dsA)]),
                .init(label: "2.5 J/cm2", variableValue: 2.5, entries: [.init(sampleUID: uidB, sample: "Sample B", device: "0deg", value: valB, source: dsB)])
            ]
        ))
        try lab.tools.keep([report])

        let saved = try lab.save([report.id])
        let update = try lab.world.update(saved)
        let stored = try #require(update.toolResults?.first)
        #expect(stored.id == report.id)
        #expect(stored.tool == "compare")
        #expect(stored.conditions?.first == "by frontEnergy" && stored.table?.hasPrefix("frontEnergy_J/cm2,sample,R_AHE_Ω,") == true && stored.datasets?.count == 2)
        #expect(stored.conditions?.contains(sampleA.substrateDisplay) == true)
        #expect(Set(stored.sampleUIDs ?? []) == Set([uidA, uidB]))
        let updateSampleUIDs = Set(update.samples.map(\.uid))
        #expect(updateSampleUIDs.isSuperset(of: [uidA, uidB]))

        // Tampered value is refused.
        let tampered = try CompareTool.run(CompareInput(
            variable: "frontEnergy",
            variableUnit: "J/cm2",
            quantity: "R_AHE",
            quantityUnit: "Ω",
            harmonic: 3,
            method: "HFE",
            groups: [
                .init(label: "1.5 J/cm2", variableValue: 1.5, entries: [.init(sampleUID: uidA, sample: sampleA.displayName, device: "0deg", value: valA * 1.2, source: dsA)]),
                .init(label: "2.5 J/cm2", variableValue: 2.5, entries: [.init(sampleUID: uidB, sample: "Sample B", device: "0deg", value: valB, source: dsB)])
            ]
        ))
        try lab.tools.keep([tampered])
        try lab.expectRefused(tampered.id, saying: "differs from SpinLab's current value")
    }
}
