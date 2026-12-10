import Foundation

enum RulesPanelSection: String, CaseIterable, Identifiable {
    case importFilters
    case filenameTokenization
    case sampleIdentification
    case workflow
    case measuringCondition
    case units
    case libraryRegistry

    var id: String { rawValue }

    /// The Units section shows the app's own unit book and has no file to load or save.
    static var editable: [RulesPanelSection] { allCases.filter { $0 != .units } }

    var displayName: String {
        switch self {
        case .importFilters:        return "Import Filters"
        case .filenameTokenization: return "Filename Tokenization"
        case .sampleIdentification: return "Sample"
        case .workflow:             return "Workflow"
        case .measuringCondition:   return "Condition"
        case .units:                return "Units"
        case .libraryRegistry:      return "Registry Import"
        }
    }
}
