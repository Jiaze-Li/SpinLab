import Foundation

/// Temporary instrumentation counters for diagnosing redundant SwiftUI body
/// rebuilds / series syncs / renders / snapshot flushes around workflow and
/// tab switches. Not thread-safe by design — all call sites are main-actor
/// SwiftUI body evaluations or main-thread store calls.
enum PerfCounters {
    static var seriesOrderPanelBody = 0
    static var seriesOrderSyncRows = 0
    static var renderCalls = 0
}

/// Single switch gating the temporary `[PERF]` instrumentation added while
/// diagnosing Workbench plot-controls rebuilds and snapshot flush churn.
/// Defaults to off so normal runs stay quiet; flip to `true` locally when
/// re-investigating a rebuild/flush regression.
enum WorkbenchPerformanceDiagnostics {
    static let isEnabled = false
}
