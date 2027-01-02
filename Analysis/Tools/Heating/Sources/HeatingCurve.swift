import AnalysisFramework

/// What lies between two neighbouring temperatures: the slope of 1ω and the mean of 3ω there.
struct HeatingStep: Equatable {
    var low: Double, high: Double
    /// dR1/dT between the two, exact for the mean of the slope.
    var slope: Double
    var first: Double, third: Double
    /// ΔT from the longitudinal 3ω, when it was measured at both.
    var oscillation: Double?
}

/// The measured values put in order: one value for each temperature, and the steps between them.
struct HeatingCurve {
    /// Values this close together are repeats of one temperature.
    static let sameTemperatureK = 1.0

    private(set) var steps: [HeatingStep] = []
    /// Temperatures with only one of the two harmonics.
    private(set) var unpaired: [Double] = []
    /// Harmonics beside 1 and 3 that were recorded as well. Heating as it is calculated here has no use for them.
    let others: [Double]
    /// The table holds at least one longitudinal value, at 1ω or 3ω.
    let longitudinal: Bool

    init(_ rows: AnalysisRows) throws {
        let (temperatures, harmonics, hall, along) = try (rows.numbers("temperature"), rows.numbers("harmonic"), rows.numbers("R_AHE"), rows.optionalNumbers("R_xx"))
        if let wrong = harmonics.first(where: { $0 < 1 || $0 != $0.rounded() }) { throw AnalysisRefusal("harmonic is a whole number, 1 for 1ω and 3 for 3ω, not \(significant(wrong))") }
        let used = rows.indices.filter { harmonics[$0] == 1 || harmonics[$0] == 3 }, recorded = Set(harmonics)
        others = recorded.subtracting([1, 3]).sorted()
        longitudinal = used.contains { along[$0] != nil }
        guard temperatures.allSatisfy({ $0 > 0 }) else { throw AnalysisRefusal("A temperature in kelvin is larger than 0") }
        // Another harmonic never stands in for one that is missing.
        if let missing = [1.0, 3].first(where: { !recorded.contains($0) }) {
            throw AnalysisRefusal("There is no \(Self.name(missing)), only \(recorded.sorted().map(Self.name).joined(separator: ", ")). Heating needs 1ω and 3ω at each temperature")
        }
        func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }

        var groups: [[Int]] = []
        for index in used.sorted(by: { temperatures[$0] < temperatures[$1] }) {
            if let first = groups.last?.first, temperatures[index] - temperatures[first] <= Self.sameTemperatureK { groups[groups.count - 1].append(index) } else { groups.append([index]) }
        }
        var points: [(temperature: Double, first: Double, third: Double, along: (Double, Double)?)] = []
        for group in groups {
            func of(_ harmonic: Double) -> [Int] { group.filter { harmonics[$0] == harmonic } }
            let temperature = mean(group.map { temperatures[$0] }) ?? 0
            guard let first = mean(of(1).map { hall[$0] }), let third = mean(of(3).map { hall[$0] }) else {
                unpaired.append(temperature)
                continue
            }
            let (alongFirst, alongThird) = (mean(of(1).compactMap { along[$0] }), mean(of(3).compactMap { along[$0] }))
            points.append((temperature, first, third, alongFirst.flatMap { a in alongThird.map { (a, $0) } }))
        }
        guard points.count >= 3 else { throw AnalysisRefusal("1ω and 3ω were both measured at \(points.count) temperature(s). A slope and something to check it with need at least 3") }
        steps = zip(points, points.dropFirst()).map { a, b in
            let width = b.temperature - a.temperature
            var oscillation: Double?
            if let low = a.along, let high = b.along, high.0 != low.0 { oscillation = -(low.1 + high.1) / ((high.0 - low.0) / width) }
            return HeatingStep(low: a.temperature, high: b.temperature, slope: (b.first - a.first) / width, first: (a.first + b.first) / 2, third: (a.third + b.third) / 2, oscillation: oscillation)
        }
    }

    static func name(_ harmonic: Double) -> String { "\(significant(harmonic))ω" }
}
