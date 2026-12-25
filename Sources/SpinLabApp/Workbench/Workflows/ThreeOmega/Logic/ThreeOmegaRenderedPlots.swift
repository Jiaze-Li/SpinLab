import Foundation

/// What re-rendering every 3ω tab reports back to the caller: the pipeline warnings.
/// The rendered images and layouts live in the tab outputs, not here.
struct ThreeOmegaRenderedPlots: Sendable {
    var pipelineWarnings: [String] = []
}
