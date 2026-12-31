import Foundation

/// Persisted order and identifiers of the 3ω tabs. Keep raw values stable for saved analyses.
enum ThreeOmegaTabKey: String, CaseIterable {
    case rahe, fieldSweep1omega, fieldSweep3omega, rahe1omegaVsT, rahe3omegaVsT
    case rahe1omegaVsDevice, rahe3omegaVsDevice, hcVsT, rtCurve, scaling, temperatureDependence
}

/// The 3ω tabs and their stable persistence keys.
enum ThreeOmegaWorkbenchTab: String, CaseIterable, Identifiable {
    case rahe                = "RAHE"
    case fieldSweep1omega    = "AHE (1ω)"
    case fieldSweep3omega    = "AHE (3ω)"
    case rahe1omegaVsT       = "RAHE (1ω)"
    case rahe3omegaVsT       = "RAHE (3ω)"
    case rahe1omegaVsDevice  = "RAHE(1ω) Dev"
    case rahe3omegaVsDevice  = "RAHE(3ω) Dev"
    case hcVsT               = "Hc"
    case rtCurve             = "RT"
    case scaling             = "Scaling Law"
    case temperatureDependence = "T dependence"

    var id: String { rawValue }

    func displayName(harmonic: Int) -> String {
        rawValue.replacingOccurrences(of: "3ω", with: "\(harmonic)ω")
    }

    /// Tabs shown in the visible 3ω workspace picker.
    /// Legacy RAHE-vs-T tabs stay addressable for restore compatibility, but are hidden from UI.
    static var visibleTabs: [ThreeOmegaWorkbenchTab] {
        allCases.filter { $0 != .rahe1omegaVsT && $0 != .rahe3omegaVsT }
    }

    /// Every tab, in persistence order.
    static let allCases = ThreeOmegaTabKey.allCases.map(Self.init)

    init(_ key: ThreeOmegaTabKey) {
        switch key {
        case .rahe: self = .rahe
        case .fieldSweep1omega: self = .fieldSweep1omega
        case .fieldSweep3omega: self = .fieldSweep3omega
        case .rahe1omegaVsT: self = .rahe1omegaVsT
        case .rahe3omegaVsT: self = .rahe3omegaVsT
        case .rahe1omegaVsDevice: self = .rahe1omegaVsDevice
        case .rahe3omegaVsDevice: self = .rahe3omegaVsDevice
        case .hcVsT: self = .hcVsT
        case .rtCurve: self = .rtCurve
        case .scaling: self = .scaling
        case .temperatureDependence: self = .temperatureDependence
        }
    }

    private var key: ThreeOmegaTabKey {
        switch self {
        case .rahe: .rahe
        case .fieldSweep1omega: .fieldSweep1omega
        case .fieldSweep3omega: .fieldSweep3omega
        case .rahe1omegaVsT: .rahe1omegaVsT
        case .rahe3omegaVsT: .rahe3omegaVsT
        case .rahe1omegaVsDevice: .rahe1omegaVsDevice
        case .rahe3omegaVsDevice: .rahe3omegaVsDevice
        case .hcVsT: .hcVsT
        case .rtCurve: .rtCurve
        case .scaling: .scaling
        case .temperatureDependence: .temperatureDependence
        }
    }

    /// Stable identity key for persistence.
    var stableKey: String { key.rawValue }

    /// Stable key used when writing new pack state.
    /// Legacy RAHE-vs-T tabs are normalized to the combined RAHE tab so new saves do not
    /// keep emitting dead legacy keys.
    var packStableKey: String {
        switch self {
        case .rahe1omegaVsT, .rahe3omegaVsT:
            return ThreeOmegaWorkbenchTab.rahe.stableKey
        default:
            return stableKey
        }
    }

    /// Resolves a persisted stable key to a current tab.
    ///
    /// `includeLegacyAliases` migrates hidden legacy RAHE-vs-T keys onto `.rahe`
    /// for active-tab restore. Tab-state restore can opt out to avoid merging old
    /// display overrides into the combined RAHE tab.
    static func tab(forStableKey key: String, includeLegacyAliases: Bool = false) -> ThreeOmegaWorkbenchTab? {
        if includeLegacyAliases {
            switch key {
            case "ahe", "rahe1omegaVsT", "rahe3omegaVsT":
                return .rahe
            default:
                break
            }
        }
        if let tab = allCases.first(where: { $0.stableKey == key }) {
            return tab
        }
        return nil
    }
}
