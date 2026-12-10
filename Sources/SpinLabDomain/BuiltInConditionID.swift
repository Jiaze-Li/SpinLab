import Foundation

/// Keys of the built-in measuring conditions in `conditionValues`. `ConditionFieldCatalog`
/// (Rules) and the parsed-hint model both read them from here.
package enum BuiltInConditionID {
    package static let temperature = "temperature"
    package static let current = "current"
    package static let field = "field"
    package static let device = "device"
    package static let phiOffset = "phiOffset"
}
