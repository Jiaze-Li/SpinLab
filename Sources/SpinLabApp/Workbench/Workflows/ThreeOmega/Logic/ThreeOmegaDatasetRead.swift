import Foundation
import SpinLabDomain

/// One selected Dataset: its place (Sample, device, temperature) as far as it is known, and what each harmonic gave.
struct ThreeOmegaDatasetRead: Sendable {
    var datasetID: String
    var sampleUID: String
    /// Normalised device name; nil when the Dataset names none.
    var device: String?
    /// Known from the data, or from the confirmed conditions when the data could not be read.
    var temperatureK: Double?
    var outcomes: [Int: ThreeOmegaStandardFigureSet.Outcome] = [:]
    /// Set when the Dataset could not be read at all; every harmonic is then a read failure.
    var failure: String?
    /// The Dataset could not be read, and nothing says it is a 3ω one: it is filed as another measurement, or its columns have
    /// no scientific meaning and it is not filed as 3ω.
    var isOtherMeasurement = false
    /// The harmonics whose signal the Dataset gives, and those (2ω and higher) that wait on a channel nobody confirmed.
    var declaredHarmonics: [Int] = []
    var unconfirmedHarmonics: [Int] = []

    static func noSignal(harmonic: Int, declared: [Int]) -> String {
        "the Dataset has no \(SignalComponent.signalName(harmonic: harmonic)) signal (it has: \(declared.map { "\($0)ω" }.joined(separator: ", ")))"
    }

    func outcome(_ harmonic: Int) -> ThreeOmegaStandardFigureSet.Outcome {
        if let failure { return .readFailure(failure) }
        return outcomes[harmonic] ?? .missingHarmonic("the Dataset has no \(SignalComponent.signalName(harmonic: harmonic)) signal")
    }
}
