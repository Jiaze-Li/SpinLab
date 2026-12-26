import Foundation
import Testing
@testable import SpinLabApp

/// Task 11 P2b: the shipped RT Mapping Book against the verified real layouts, through the real
/// parsers. Numbers are synthetic.
@Suite("RT default Mapping Book")
struct RTDefaultMappingTests {
    typealias P = P2a
    typealias F = RTFixtures

    private func refusal(
        _ bytes: Data, name: String, channels: [String]? = ["ch2"], sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> String? {
        let e = try F.makeEnv(); defer { P.cleanup(e) }
        let source = try P.ingest(e, name: name, bytes: bytes, channels: channels)
        let result = try P.standardize(e, source, name: name)
        #expect(try P.count(e, "SELECT 1 AS x FROM assets WHERE kind = 'dataset';") == (result.datasetIDs.isEmpty ? 0 : 1),
                sourceLocation: sourceLocation)
        _ = try e.service.readSource(sourceID: source, rootURL: e.root)
        guard case let .notStandardized(code, _) = result else { return nil }
        return code
    }

    @Test("Shipped profiles are pinned: changing their content needs a new version here")
    func pinned() throws {
        let book = try #require(MeasurementMappingBookLoader.decode(Data(try F.defaultBookText().utf8)).book)
        let pins = try book.profiles.map { "\($0.id)@\($0.version) \($0.applicability.requiredWorkflowID) \(try $0.contentHash())" }
        #expect(pins == [
            "rt_ppms_resistivity@3 RT 3ea938ddf299d93b6115b4524f0b0dadd0c67b9532180d80a08d2d37acf94c7c",
            "rt_zurich_lvm@1 RT 3a59f4674cdc2e6e763cd848fc4f91411b34dd39a29ba6d57a58528f91d8dd46",
            "ahe_ppms_resistivity@1 AHE 09497affff5840cea48389ba819174dad795ca9b5d129459760e59867df9d450",
            "threeomega_zurich_lvm@2 3w 48904bc41be02a341e3ffc7fe81a5a8451d097b0c49958e7be34e7b6234bbb7c",
            "threeomega_zurich_lvm_1omega_only@2 3w e5e7ccdd6b7ff5c8a3b3f63d561214ac45f58d70175a0a860b6c348032e908f7",
            "threeomega_csv_sr830@4 3w c74ebc29b5396741323c8cac2b1da0209d3e9172d7ef32c661d52216f4ed26f1",
            "mr_ppms_resistivity@1 MR f30a14a3efd9869e2a7f15d9d739e40cb246637abe5844e35ad2117c1823d1e5",
            "ahe_zurich_lvm@1 ahe 903d6763e89992fc5c973c42d28cc550341e90a9e9ed46b7892d24cfbad903db",
            "threeomega_zurich_lvm_3omega_only@1 3w 40b7e8166f695cde00ef510a84adc806eb0277e8c7d36b7fff6a8557d4f47d55",
            "threeomega_zurich_lvm_2nd_only_3omega@1 3w f4805146fe0783a4ef25b19fbbf2fa658e9daf3a96a0a6d87fd1e6ab73f7dabb",
            "threeomega_zurich_lvm_2omega_only@1 3w d455bc3d7de96b099b42a9cc6d52356b0e3a14244d5b3bdd60409f9b05be1406",
            "threeomega_zurich_lvm_21col_3omega_only@1 3w 1d3e95a168c46f95abd9ecc8f00f3748b144905fb28a01f6c3439b280189d226",
            "threeomega_zurich_lvm_21col_1omega_only@1 3w b066cae386f3d303c63e1f25b9587d3c30d0c59ae3b8894f78b85f273ca37fb2"
        ])
    }

    @Test("PPMS: the confirmed bridge is a DC (current reversal) Rxx; its excitation is kept per row; others stay unmapped",
          arguments: ["Ohm", "Ohm-m"])
    func ppms(resistivityUnit: String) throws {
        let e = try F.makeEnv(); defer { P.cleanup(e) }
        let source = try P.ingest(e, name: "ch2_smp_RT.dat", bytes: F.ppms(resistivityUnit: resistivityUnit))
        let resolved = try P.resolve(e, try #require(try P.standardize(e, source, name: "ch2_smp_RT.dat").datasetIDs.first))
        let temperature = try resolved.requireUniqueColumn(.init(quantity: .temperature, role: .sweepAxis))
        #expect(temperature.values == [300, 10, 150])
        let resistance = try resolved.requireUniqueColumn(.init(quantity: .rxx, role: .longitudinal, channelID: "ch2"))
        #expect(resistance.values == [120.5, 45.25, 80] && resistance.semantics.harmonic == .dc)
        let excitation = try resolved.requireUniqueColumn(.init(quantity: .current, role: .excitation, channelID: "ch2"))
        // Canonical current is mA; the file records uA.
        #expect(excitation.semantics.amplitudeBasis == .dc && abs(excitation.values[2] - 0.095) < 1e-12)
        #expect(try resolved.matchingColumns(.init(quantity: .rxx)).count == 1)
    }

    @Test("PPMS: an empty confirmed bridge, no channel or an unknown column refuse")
    func ppmsChannels() throws {

        let onlyOne = F.ppms(resistance: [1: ["1", "2", "3"]])
        #expect(try refusal(onlyOne, name: "a_RT.dat", channels: ["ch2"]) == "missing_required_signal")
        #expect(try refusal(F.ppms(), name: "a_RT.dat", channels: nil) == "channel_unconfirmed")
        #expect(try refusal(F.ppms(extraColumns: ["New Column"]), name: "a_RT.dat") == "undeclared_columns")
        for name in ["a_2w_RT.dat", "a_3w_RT.dat", "a_2ω_RT.dat", "a_3ω_RT.dat", "a_Rxy_RT.dat"] {
            #expect(try refusal(F.ppms(), name: name) == "mapping_missing", "\(name)")
        }
        // A real zero is a value.
        #expect(try refusal(F.ppms(resistance: [2: ["0", "0", "0"]]), name: "z_RT.dat") == nil)
    }

    @Test("LVM: temperature and 1st R_H are the file channel's 1ω Rxx, X is RMS volts and the current condition is peak")
    func lvm() throws {
        let e = try F.makeEnv(); defer { P.cleanup(e) }
        let bytes = F.lvm()
        let file = try WP1SourceIngestTests.writeFile(bytes, name: "Rxx_RT_Iac_0.001 A.lvm")
        let source = try e.service.ingestSource(
            SourceIngestRequest(
                sourceFileURL: file, targetSampleUID: e.s.uidA, operationID: UUID().uuidString,
                context: SourceContextInput(workflowID: "RT", workflowOrigin: .manual, conditions: [
                    "current": ContextConditionValue(value: "1mA", origin: .rule)
                ]),
                effectiveChannels: nil
            ), rootURL: e.root
        ).sourceID
        let resolved = try P.resolve(e, try #require(try P.standardize(e, source, name: "a.lvm").datasetIDs.first))
        #expect(resolved.effectiveChannels?.map(\.id) == ["file"])
        #expect(try resolved.requireUniqueColumn(.init(quantity: .temperature, role: .sweepAxis)).values == [300, 10, 150])
        let resistance = try resolved.requireUniqueColumn(.init(quantity: .rxx, role: .longitudinal, channelID: "file"))
        #expect(resistance.values == [120.5, 45.25, 80] && resistance.semantics.harmonic == .order(1))
        let voltage = try resolved.requireUniqueColumn(.init(quantity: .voltage, harmonic: .order(1), component: .x))
        #expect(voltage.semantics.amplitudeBasis == .rms && voltage.values == [0.01, 0.01, 0.01])
        #expect(resolved.conditions["current"] == "1mA")
        #expect(try e.service.readSource(sourceID: source, rootURL: e.root).bytes == bytes)
    }

    @Test("LVM: 21 columns, a harmonic or transverse marker in the name, another header or no valid Rxx refuse")
    func lvmRefusals() throws {
        #expect(try refusal(F.lvm(width: 21), name: "a_RT.lvm", channels: nil) == "mapping_missing")
        for name in ["a_2w_RT.lvm", "a_3w_RT.lvm", "a_2ω_RT.lvm", "a_3ω_RT.lvm", "a_Rxy_RT.lvm"] {
            #expect(try refusal(F.lvm(), name: name, channels: nil) == "mapping_missing", "\(name)")
        }
        let renamed = String(decoding: F.lvm(), as: UTF8.self).replacingOccurrences(of: "Temp", with: "Field")
        #expect(try refusal(Data(renamed.utf8), name: "a_RT.lvm", channels: nil) == "mapping_missing")
        #expect(try refusal(F.lvm(resistance: ["NaN", "NaN", "NaN"]), name: "a_RT.lvm", channels: nil) == "missing_required_signal")
        #expect(try refusal(F.lvm(), name: "a_RT.lvm", channels: ["ch1"]) == "channel_conflict")
    }
}
