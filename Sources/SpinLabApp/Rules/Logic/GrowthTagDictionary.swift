import Foundation

/// The Tag Dictionary: the single, code-owned authority for what a Growth parameter *is*
/// (stable ID, English label, value type, canonical unit, accepted unit spellings and
/// built-in header aliases; the comment above each Tag says what it means). Forms, Rules Book, Excel headers and files only *reference* these
/// Tags; none of them may redefine a Tag's meaning or unit. Contract: design-growth-data-contract
/// §4 and §5.1.
enum GrowthValueKind: String, Codable, Hashable, Sendable {
    case date
    case text
    case double
    case integer
    case boolean
}

struct GrowthTagDefinition: Hashable, Sendable {
    let id: String
    let label: String
    let kind: GrowthValueKind
    /// Canonical stored unit. `nil` when the Tag is unitless or its unit is not confirmed
    /// (RHEED values: no unit is invented).
    let canonicalUnit: String?
    /// Accepted unit spellings (lowercased, no spaces) → exact decimal factor to the canonical unit.
    /// The empty spelling means "bare number, already canonical".
    let acceptedUnits: [String: Decimal]
    /// Extra spellings accepted only for historical inputs (e.g. old PLD pulse columns that recorded
    /// "2000 ps" for 2000 pulses). Never accepted for interactive input.
    let historicalUnits: [String: Decimal]
    let minimum: Double?
    let minimumIsExclusive: Bool

    init(
        id: String,
        label: String,
        kind: GrowthValueKind,
        canonicalUnit: String? = nil,
        acceptedUnits: [String: Decimal] = [:],
        historicalUnits: [String: Decimal] = [:],
        minimum: Double? = nil,
        minimumIsExclusive: Bool = false
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.canonicalUnit = canonicalUnit
        self.acceptedUnits = acceptedUnits
        self.historicalUnits = historicalUnits
        self.minimum = minimum
        self.minimumIsExclusive = minimumIsExclusive
    }

    /// The one range rule for numbers, used by interactive/file parsing and by Rules Book defaults alike.
    func satisfiesMinimum(_ number: Double) -> Bool {
        guard let minimum else { return true }
        return minimumIsExclusive ? number > minimum : number >= minimum
    }

    /// Whether an already-typed value (a Rules Book default) satisfies the same contract that
    /// interactive and file input must satisfy: finite, in range, whole where required, a real
    /// calendar date in canonical form.
    func isValidStoredValue(_ value: GrowthValue) -> Bool {
        guard let typed = value.coerced(to: kind) else { return false }
        switch typed {
        case .double(let number):
            return number.isFinite && satisfiesMinimum(number)
        case .integer(let number):
            return satisfiesMinimum(Double(number))
        case .text(let text):
            guard kind == .date else { return true }
            if case .canonical(let canonical) = GrowthTagDictionary.parseFullDate(text), canonical == text { return true }
            return false
        case .boolean:
            return true
        case .unknown:
            return false
        }
    }
}

/// Result of reading a full year-month-day date written with any accepted separator.
enum GrowthFullDate: Equatable, Sendable {
    /// A real calendar date, in its canonical `YYYY-MM-DD` form.
    case canonical(String)
    /// Shaped like a full date but not a real calendar date (e.g. 2024-02-30).
    case notACalendarDate
    /// Shaped like a full date but a part is not a number that fits.
    case unparseable
    /// Not shaped like a full date at all.
    case noMatch
}

/// Where a header alias points: a single Tag, or one of the two historical composite columns whose
/// text expands into several Tags (reusing the existing Registry energy/pulse semantic parsers).
enum GrowthAliasTarget: Hashable, Sendable {
    case tag(String)
    case energyComposite
    case pulseComposite

    static let energyCompositeToken = "@energy"
    static let pulseCompositeToken = "@pulses"

    init(token: String) {
        switch token {
        case Self.energyCompositeToken: self = .energyComposite
        case Self.pulseCompositeToken: self = .pulseComposite
        default: self = .tag(token)
        }
    }

    var token: String {
        switch self {
        case .tag(let id): return id
        case .energyComposite: return Self.energyCompositeToken
        case .pulseComposite: return Self.pulseCompositeToken
        }
    }
}

struct GrowthBuiltinAlias: Hashable, Sendable {
    let header: String
    /// Growth types the alias applies to. Empty = every type. A header such as `厚度` means growth
    /// pulses in PLD context and is deliberately NOT mapped for other processes.
    let growthTypes: Set<String>
    let target: GrowthAliasTarget
}

enum GrowthTypeID {
    static let pld = "pld"
    static let sputtering = "sputtering"
}

enum GrowthTagDictionary {
    /// Bumped whenever a Tag definition, unit table or built-in alias changes.
    static let version = "growth-tags-1"
    static let growthDateTagID = "growthDate"

    private static func units(_ pairs: [(String, Decimal)]) -> [String: Decimal] {
        Dictionary(uniqueKeysWithValues: pairs)
    }

    private static let temperatureUnits = units([("", 1), ("°c", 1), ("℃", 1), ("c", 1), ("degc", 1)])
    private static let pressureUnits = units([("", 1), ("mtorr", 1), ("mt", 1), ("torr", 1000)])
    private static let energyUnits = units([("", 1), ("mj", 1), ("j", 1000)])
    private static let pulseUnits = units([("", 1), ("pulses", 1), ("pulse", 1), ("shots", 1)])
    private static let frequencyUnits = units([("", 1), ("hz", 1), ("khz", 1000)])

    static let tags: [GrowthTagDefinition] = [
        // Calendar date the growth actually took place (same authority as the Growth's occurrence time).
        GrowthTagDefinition(id: growthDateTagID, label: "Growth Date", kind: .date),
        // Laboratory where the growth was performed.
        GrowthTagDefinition(id: "lab", label: "Lab", kind: .text),
        // Material grown.
        GrowthTagDefinition(id: "material", label: "Material", kind: .text),
        // Substrate temperature during growth.
        GrowthTagDefinition(id: "growthTemperature", label: "Growth Temperature",
                            kind: .double, canonicalUnit: "°C", acceptedUnits: temperatureUnits, minimum: -273.15),
        // Oxygen background pressure during growth.
        GrowthTagDefinition(id: "oxygenPressure", label: "Oxygen Pressure",
                            kind: .double, canonicalUnit: "mTorr", acceptedUnits: pressureUnits, minimum: 0),
        // Target-to-substrate distance (substrate height).
        GrowthTagDefinition(id: "sampleHeight", label: "Sample Height",
                            kind: .double, canonicalUnit: "mm", acceptedUnits: units([("", 1), ("mm", 1), ("cm", 10)]), minimum: 0),
        // Laser energy in front of the mirror / pre-optics.
        GrowthTagDefinition(id: "frontEnergy", label: "Front Energy",
                            kind: .double, canonicalUnit: "mJ", acceptedUnits: energyUnits, minimum: 0),
        // Laser output energy.
        GrowthTagDefinition(id: "laserOutputEnergy", label: "Laser Output Energy",
                            kind: .double, canonicalUnit: "mJ", acceptedUnits: energyUnits, minimum: 0),
        // Laser high-voltage setting.
        GrowthTagDefinition(id: "laserVoltage", label: "Laser Voltage",
                            kind: .double, canonicalUnit: "kV", acceptedUnits: units([("", 1), ("kv", 1), ("v", Decimal(string: "0.001")!)]), minimum: 0),
        // Whether the attenuator was in the beam path.
        GrowthTagDefinition(id: "attenuator", label: "Attenuator", kind: .boolean),
        // Pulses fired before growth (pre-ablation).
        GrowthTagDefinition(id: "prePulseCount", label: "Pre-ablation Pulses",
                            kind: .integer, canonicalUnit: "pulses", acceptedUnits: pulseUnits, historicalUnits: units([("ps", 1)]), minimum: 0),
        // Pulse frequency during pre-ablation.
        GrowthTagDefinition(id: "prePulseFrequency", label: "Pre-ablation Frequency",
                            kind: .double, canonicalUnit: "Hz", acceptedUnits: frequencyUnits, minimum: 0, minimumIsExclusive: true),
        // Pulses fired during growth. Never a thickness or a time.
        GrowthTagDefinition(id: "growthPulseCount", label: "Growth Pulses",
                            kind: .integer, canonicalUnit: "pulses", acceptedUnits: pulseUnits, historicalUnits: units([("ps", 1)]), minimum: 0),
        // Pulse frequency during growth.
        GrowthTagDefinition(id: "growthPulseFrequency", label: "Growth Pulse Frequency",
                            kind: .double, canonicalUnit: "Hz", acceptedUnits: frequencyUnits, minimum: 0, minimumIsExclusive: true),
        // RHEED grid setting (device convention; unit unconfirmed).
        GrowthTagDefinition(id: "rheedGrid", label: "RHEED Grid", kind: .double, acceptedUnits: ["": 1]),
        // RHEED focus setting (device convention; unit unconfirmed).
        GrowthTagDefinition(id: "rheedFocus", label: "RHEED Focus", kind: .double, acceptedUnits: ["": 1]),
        // RHEED X1 setting (device convention; unit unconfirmed).
        GrowthTagDefinition(id: "rheedX1", label: "RHEED X1", kind: .double, acceptedUnits: ["": 1]),
        // RHEED Y1 setting (device convention; unit unconfirmed).
        GrowthTagDefinition(id: "rheedY1", label: "RHEED Y1", kind: .double, acceptedUnits: ["": 1]),
        // RHEED X2 setting (device convention; unit unconfirmed).
        GrowthTagDefinition(id: "rheedX2", label: "RHEED X2", kind: .double, acceptedUnits: ["": 1]),
        // RHEED Y2 setting (device convention; unit unconfirmed).
        GrowthTagDefinition(id: "rheedY2", label: "RHEED Y2", kind: .double, acceptedUnits: ["": 1]),
        // Sputtering: only the defined, process-specific Tags. Working Pressure is not Oxygen Pressure;
        // Film Thickness is not Growth Pulses.

        // Sputtering power.
        GrowthTagDefinition(id: "sputterPower", label: "Sputter Power",
                            kind: .double, canonicalUnit: "W", acceptedUnits: units([("", 1), ("w", 1), ("kw", 1000)]), minimum: 0),
        // Sputtering working-gas pressure.
        GrowthTagDefinition(id: "workingPressure", label: "Working Pressure",
                            kind: .double, canonicalUnit: "mTorr", acceptedUnits: pressureUnits, minimum: 0),
        // Sputter deposition time.
        GrowthTagDefinition(id: "depositionTime", label: "Deposition Time",
                            kind: .double, canonicalUnit: "s", acceptedUnits: units([("", 1), ("s", 1), ("sec", 1), ("min", 60), ("h", 3600)]), minimum: 0),
        // Deposited film thickness.
        GrowthTagDefinition(id: "filmThickness", label: "Film Thickness",
                            kind: .double, canonicalUnit: "nm", acceptedUnits: units([("", 1), ("nm", 1), ("um", 1000), ("μm", 1000), ("µm", 1000)]), minimum: 0)
    ]

    private static let byID: [String: GrowthTagDefinition] = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })

    static func tag(_ id: String) -> GrowthTagDefinition? { byID[id] }

    /// Built-in default header aliases (§5.1 layer (a)). Shipped with the app, never written into a
    /// user file. Only mappings confirmed by the contract (§7.1) or identical to the Tag's own
    /// meaning are listed; PLD-only historical columns are scoped to PLD.
    static let builtinAliases: [GrowthBuiltinAlias] = {
        let pld: Set<String> = [GrowthTypeID.pld]
        func alias(_ header: String, _ types: Set<String>, _ target: GrowthAliasTarget) -> GrowthBuiltinAlias {
            GrowthBuiltinAlias(header: header, growthTypes: types, target: target)
        }
        return [
            alias("生长温度", [], .tag("growthTemperature")),
            alias("氧压", [], .tag("oxygenPressure")),
            alias("靶机距", pld, .tag("sampleHeight")),
            alias("衬底高度", pld, .tag("sampleHeight")),
            alias("样品高度", pld, .tag("sampleHeight")),
            alias("能量", pld, .energyComposite),
            alias("镜前能量", pld, .energyComposite),
            alias("衰减镜", pld, .tag("attenuator")),
            alias("厚度", pld, .tag("growthPulseCount")),
            alias("生长次数", pld, .tag("growthPulseCount")),
            alias("预打次数", pld, .tag("prePulseCount")),
            alias("预打频率", pld, .tag("prePulseFrequency")),
            alias("生长频率", pld, .tag("growthPulseFrequency")),
            alias("预打/生长次数", pld, .pulseComposite),
            alias("生长日期", [], .tag(growthDateTagID)),
            alias("材料", [], .tag("material")),
            alias("实验室", [], .tag("lab"))
        ]
    }()

    private static let fullDatePattern = try! NSRegularExpression(pattern: #"^(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*日?$"#)

    /// The one canonical form of a Growth date (`YYYY-MM-DD`, UTC Gregorian calendar), shared by
    /// raw-input parsing and by validation of stored values.
    static func parseFullDate(_ raw: String) -> GrowthFullDate {
        let range = NSRange(raw.startIndex..., in: raw)
        guard let match = fullDatePattern.firstMatch(in: raw, range: range) else { return .noMatch }
        func part(_ i: Int) -> Int? { Range(match.range(at: i), in: raw).flatMap { Int(raw[$0]) } }
        guard let year = part(1), let month = part(2), let day = part(3) else { return .unparseable }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let components = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: components),
              calendar.dateComponents([.year, .month, .day], from: date) == components else {
            return .notACalendarDate
        }
        return .canonical(String(format: "%04d-%02d-%02d", year, month, day))
    }

    /// Header normalisation shared by every alias lookup: compatibility-fold, lowercase, drop spaces
    /// and separators, so `Oxygen  Pressure`, `oxygen_pressure` and `氧压：` resolve consistently.
    static func normalizedHeader(_ raw: String) -> String {
        let folded = raw.precomposedStringWithCompatibilityMapping.lowercased()
        let drop = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":：()（）/\\_-.,，"))
        return String(folded.unicodeScalars.filter { !drop.contains($0) })
    }
}
