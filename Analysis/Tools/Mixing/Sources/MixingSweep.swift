import AnalysisFramework

/// A straight line through the readings at one end of a sweep.
struct MixingEnd {
    let count: Int, slope: Double, atZero: Double
    /// The sum of the squared distances from the line.
    let rest: Double
    /// What a distance of 1 does to the slope and to the value at zero field.
    let slopeError: Double, atZeroError: Double

    init?(_ readings: [(field: Double, voltage: Double)]) {
        let n = Double(readings.count), x = readings.map(\.field), y = readings.map(\.voltage)
        guard n >= 4 else { return nil }
        let meanX = x.reduce(0, +) / n, meanY = y.reduce(0, +) / n, spread = x.map { ($0 - meanX) * ($0 - meanX) }.reduce(0, +)
        guard spread > 0 else { return nil }
        let slope = zip(x, y).map { ($0 - meanX) * ($1 - meanY) }.reduce(0, +) / spread, atZero = meanY - slope * meanX
        (count, self.slope, self.atZero) = (readings.count, slope, atZero)
        rest = zip(x, y).map { ($1 - slope * $0 - atZero) * ($1 - slope * $0 - atZero) }.reduce(0, +)
        (slopeError, atZeroError) = ((1 / spread).squareRoot(), (1 / n + meanX * meanX / spread).squareRoot())
    }
}

/// The parts of one Hall sweep.
struct MixingSweep {
    /// Where the ends begin, as SpinLab takes the height of a loop.
    static let endsBegin = 0.7
    let harmonic: Int, device: String, place: String, temperature: Double
    /// Half the height of the loop, what is the same at both ends, and how much of that the field changes; in volt.
    let height: Double, constant: Double, changing: Double
    /// Standard errors from the distances of the readings from the two lines.
    let heightError: Double, changingError: Double

    init?(harmonic: Int, device: String, place: String, temperature: Double, readings: [(field: Double, voltage: Double)]) {
        let largest = min(readings.map(\.field).max() ?? 0, -(readings.map(\.field).min() ?? 0))
        guard largest > 0, let up = MixingEnd(readings.filter { $0.field > Self.endsBegin * largest }), let down = MixingEnd(readings.filter { $0.field < -Self.endsBegin * largest }), Set(readings.map(\.voltage)).count > 1 else { return nil }
        (self.harmonic, self.device, self.place, self.temperature) = (harmonic, device, place, temperature)
        height = (up.atZero - down.atZero) / 2
        constant = (up.atZero + down.atZero) / 2
        changing = (up.slope - down.slope) / 2 * largest
        let scatter = ((up.rest + down.rest) / Double(up.count + down.count - 4)).squareRoot()
        func half(_ a: Double, _ b: Double) -> Double { scatter * (a * a + b * b).squareRoot() / 2 }
        (heightError, changingError) = (half(up.atZeroError, down.atZeroError), half(up.slopeError, down.slopeError) * largest)
    }

    /// Below two standard errors a multiple of the height means nothing.
    var hasLoop: Bool { abs(height) > 2 * heightError }
    var ofHeight: Double { abs(changing / height) }
}

/// All sweeps of a table.
struct Mixings {
    private(set) var sweeps: [MixingSweep] = []
    /// Sweeps that do not reach far enough at both signs of the field, or repeat one reading.
    private(set) var unchecked: [String] = []

    init(_ rows: AnalysisRows) throws {
        let (names, fields, harmonics, voltages) = try (rows.texts("sweep"), rows.numbers("field"), rows.numbers("harmonic"), rows.numbers("voltage"))
        let (devices, temperatures, currents, frequencies) = try (rows.texts("device"), rows.optionalNumbers("temperature"), rows.optionalNumbers("current"), rows.optionalNumbers("frequency"))
        let severalCurrents = Set(currents.compactMap { $0 }.map { significant($0) }).count > 1, severalFrequencies = Set(frequencies.compactMap { $0 }.map { significant($0) }).count > 1
        if let wrong = harmonics.first(where: { ![1, 2, 3].contains($0) }) { throw AnalysisRefusal("harmonic is 1, 2 or 3 here, not \(significant(wrong))") }
        struct Key: Hashable { var name: String, harmonic: Int }
        for (key, own) in Dictionary(grouping: rows.indices, by: { Key(name: names[$0] ?? "", harmonic: Int(harmonics[$0])) }).sorted(by: { ($0.key.harmonic, $0.key.name) < ($1.key.harmonic, $1.key.name) }) {
            let any = own[0]
            var place = [temperatures[any].map { "\(significant($0)) K" } ?? key.name]
            if severalCurrents, let current = currents[any] { place.append("\(significant(current * 1000)) mA") }
            if severalFrequencies, let frequency = frequencies[any] { place.append("\(significant(frequency)) Hz") }
            let words = place.joined(separator: " "), device = devices[any] ?? ""
            if let sweep = MixingSweep(harmonic: key.harmonic, device: device, place: words, temperature: temperatures[any] ?? 0, readings: own.map { (fields[$0], voltages[$0]) }) {
                sweeps.append(sweep)
            } else {
                unchecked.append("\(key.harmonic)ω \(device.isEmpty ? "" : "\(device) ")\(words)")
            }
        }
        guard !sweeps.isEmpty else { throw AnalysisRefusal("No sweep has 4 readings beyond \(MixingSweep.endsBegin) of its largest field at both signs of the field, and readings that differ, so its two ends cannot be compared") }
    }
}
