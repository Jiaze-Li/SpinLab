import AnalysisFramework

/// The 3ω of one sweep beside its 1ω.
struct BackgroundSweep {
    let device: String
    /// The temperature, and what else differs between the sweeps.
    let place: String
    let temperature: Double
    /// |mean 3ω| / (|mean 1ω| + half of what 1ω spans).
    let share: Double
    /// Mean 3ω by mean 1ω; nil when the mean of 1ω is 0.
    let ofMean: Double?
    /// The slope of 3ω against 1ω along the sweep; nil when 1ω does not change.
    let ofLoop: Double?

    /// nil where nothing can be divided by: 1ω is 0 all along.
    init?(device: String, place: String, temperature: Double, first: [Double], third: [Double]) {
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }
        let (meanFirst, meanThird) = (mean(first), mean(third)), half = ((first.max() ?? 0) - (first.min() ?? 0)) / 2
        guard abs(meanFirst) + half > 0 else { return nil }
        let spread = first.map { ($0 - meanFirst) * ($0 - meanFirst) }.reduce(0, +)
        (self.device, self.place, self.temperature) = (device, place, temperature)
        share = abs(meanThird) / (abs(meanFirst) + half)
        ofMean = meanFirst == 0 ? nil : meanThird / meanFirst
        ofLoop = half == 0 || spread == 0 ? nil : zip(first, third).map { ($0 - meanFirst) * ($1 - meanThird) }.reduce(0, +) / spread
    }
}

/// All sweeps of a table.
struct Backgrounds {
    /// Fewer common readings say little of a mean and nothing of a slope.
    static let fewestReadings = 4

    private(set) var sweeps: [BackgroundSweep] = []
    /// 3ω sweeps that could not be checked, by reason.
    private(set) var unchecked: [(reason: String, places: [String])] = []

    init(_ rows: AnalysisRows) throws {
        let (names, points, harmonics, voltages) = try (rows.texts("sweep"), rows.numbers("point"), rows.numbers("harmonic"), rows.numbers("voltage"))
        let (devices, temperatures, currents, frequencies) = try (rows.texts("device"), rows.optionalNumbers("temperature"), rows.optionalNumbers("current"), rows.optionalNumbers("frequency"))
        let severalCurrents = Set(currents.compactMap { $0 }.map { significant($0) }).count > 1, severalFrequencies = Set(frequencies.compactMap { $0 }.map { significant($0) }).count > 1
        var left: [String: [String]] = [:]
        let grouped = Dictionary(grouping: rows.indices.filter { harmonics[$0] == 1 || harmonics[$0] == 3 }) { names[$0] ?? "" }
        var order: [(device: String, temperature: Double, name: String, own: [Int], any: Int)] = grouped.compactMap { name, own in
            guard let any = own.first(where: { harmonics[$0] == 3 }) else { return nil }
            return (devices[any] ?? "", temperatures[any] ?? 0, name, own, any)
        }
        order.sort { ($0.device, $0.temperature, $0.name) < ($1.device, $1.temperature, $1.name) }
        for (device, temperature, name, own, any) in order {
            func values(_ harmonic: Double) throws -> [Double: Double] {
                try own.filter { harmonics[$0] == harmonic }.reduce(into: [:]) { found, row in
                    guard found.updateValue(voltages[row], forKey: points[row]) == nil else { throw AnalysisRefusal("The sweep \(name) has the point \(significant(points[row], 6)) of \(significant(harmonic))ω twice. Give every repeat a sweep name of its own") }
                }
            }
            let (first, third) = try (values(1), values(3)), common = first.keys.filter { third[$0] != nil }.sorted()
            var place = [temperatures[any].map { "\(significant($0)) K" } ?? name]
            if severalCurrents, let current = currents[any] { place.append("\(significant(current * 1000)) mA") }
            if severalFrequencies, let frequency = frequencies[any] { place.append("\(significant(frequency)) Hz") }
            let words = place.joined(separator: " ")
            func leave(_ why: String) { left[why, default: []].append(device.isEmpty ? words : "\(device) \(words)") }
            if first.isEmpty {
                leave("没有同时记录 1ω")
            } else if common.count < Self.fewestReadings {
                leave("1ω 和 3ω 一起读的点不到 \(Self.fewestReadings) 个")
            } else if let sweep = BackgroundSweep(device: device, place: words, temperature: temperature, first: common.compactMap { first[$0] }, third: common.compactMap { third[$0] }) {
                sweeps.append(sweep)
            } else {
                leave("1ω 全是 0")
            }
        }
        unchecked = left.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        guard !sweeps.isEmpty else { throw AnalysisRefusal("No 3ω could be checked. \(unchecked.isEmpty ? "The table has no row with harmonic 3" : unchecked.map { "\($0.reason)：\($0.places.joined(separator: "、"))" }.joined(separator: "；"))") }
    }
}
