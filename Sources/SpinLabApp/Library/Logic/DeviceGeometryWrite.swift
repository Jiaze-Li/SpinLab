import Foundation

/// The saved Sample and, when marking dependent Plots out of date failed after the save, why.
struct DeviceGeometryWrite {
    let sample: LibrarySample
    let staleMarkingWarning: String?
}
