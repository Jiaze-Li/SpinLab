/// Every workflow pack carries the search query supplied by the shell when saving.
protocol SearchQueryTextInjectable {
    var searchQueryText: String { get set }
}

/// Ingestion result carrying a device identifier used by the shared `autoPackLabel()` default.
protocol DeviceScopedIngestionResult {
    var device: String { get }
}

/// Common `autoPackLabel()` algorithm: sample/substrate, optionally suffixed with a device name.
/// Pass `device: nil` (or an empty string) for workflows whose result carries no device name
/// (AHE, RSM) to reproduce their sample-only fallback behavior exactly.
func analysisPackLabel(sampleBatchAndSubstrate: String?, device: String?, fallback: String) -> String {
    let sample = sampleBatchAndSubstrate ?? fallback
    guard let device, !device.isEmpty else { return sample }
    return "\(sample) \(device)"
}
