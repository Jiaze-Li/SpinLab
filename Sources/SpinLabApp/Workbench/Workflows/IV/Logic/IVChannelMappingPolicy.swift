import Foundation

/// Which signal component (X or Y) a lock-in channel is read as after an analysis.
/// The user's explicit pick is final: it is kept for the next sample, and when the new file's
/// auto-detected component differs the run says so instead of changing the pick.
enum IVChannelMappingPolicy {
    struct Outcome: Equatable, Sendable {
        var component: IVSignalComponent
        var warning: String?
    }

    static func resolve(channel: String, chosen: IVSignalComponent?, detected: IVSignalComponent) -> Outcome {
        guard let chosen else { return Outcome(component: detected, warning: nil) }
        guard chosen != detected else { return Outcome(component: chosen, warning: nil) }
        return Outcome(
            component: chosen,
            warning: "\(channel) keeps your choice \(chosen.rawValue.uppercased()); this file's signal is mostly in \(detected.rawValue.uppercased())."
        )
    }
}
