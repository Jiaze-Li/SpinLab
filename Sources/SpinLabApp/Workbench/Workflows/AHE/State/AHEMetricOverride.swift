/// Manual correction offered when assigning a measured AHE result to a Sample.
struct WorkbenchMetricOverrideCandidate: Equatable, Sendable {
    /// The corrected value the user wants to store instead of the auto-extracted value.
    var proposedValue: Double
    /// Free-text reason for the correction (shown in future audit UI).
    var reason: String
}
