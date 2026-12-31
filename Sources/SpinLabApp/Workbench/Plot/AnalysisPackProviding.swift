import CryptoKit
import Foundation
import SpinLabDomain

// MARK: - AnalysisPackProviding

/// Shell-level protocol for workflow stores that support save/load/vault integration.
///
/// Conformers provide workflow-specific config+result types; the protocol
/// extension supplies all common save/load/dirty-check logic.
///
/// What the protocol handles (shell):
/// - Finding existing packs by fingerprint
/// - Creating / updating packs in the vault
/// - Dirty-check (SHA256 comparison)
/// - Loading and decoding packs
///
/// What conformers provide (workflow):
/// - What to save: `buildPackConfig()` / `buildPackResult()`
/// - How to restore: `restoreFromPack(config:result:pack:restoreSearchState:)`
/// - Identity: `workflowID`, `packInputFiles`, `cachedSampleKeys`
/// - Display label: `autoPackLabel()`
@MainActor
protocol AnalysisPackProviding: AnyObject {
    associatedtype PackConfig: Codable
    associatedtype PackResult: Codable

    // MARK: - Storage (stored properties on conformer)

    var vault: AnalysisVault? { get set }
    var activePackID: AnalysisPack.ID? { get set }
    var analysisMessage: String? { get set }

    // MARK: - Workflow identity

    var workflowID: String { get }

    // MARK: - Snapshot builders (workflow-specific)

    func buildPackConfig() -> PackConfig
    func buildPackResult() -> PackResult
    func autoPackLabel() -> String

    // MARK: - Fingerprint inputs

    var cachedInputFiles: [String] { get }
    /// AFM excludes standard Dataset identities from file-based fingerprints.
    var packInputFiles: [String] { get }
    var cachedSampleKeys: [String] { get }
    /// Non-nil for workflows that include an RT file in fingerprint (3ω).
    var packRTFilePath: String? { get }

    // MARK: - Guard: does the workflow have a result worth saving?

    var hasAnalysisResult: Bool { get }

    /// False when the current analysis cannot be stored as a V1 Pack (a standard V2 Dataset input).
    /// Default true: every other workflow keeps its V1 behavior unchanged.
    var packSupported: Bool { get }
    var packUnsupportedMessage: String { get }

    // MARK: - Restore (workflow-specific)

    /// Decode pack blobs and restore all workflow state. Called by default `loadPack`.
    /// `activePackID` and `analysisMessage` are set by the caller — do not set them here.
    func restoreFromPack(config: PackConfig, result: PackResult, pack: AnalysisPack,
                         restoreSearchState: @escaping ([WorkflowMeasurementSearchHit], String) -> Void,
                         seedSelection: @escaping (Set<String>, [WorkflowMeasurementSearchHit]) -> Void)

    // MARK: - Warnings

    // MARK: - Pre-load teardown (workflow-specific)

    /// Cancel in-flight tasks before loading a pack. Default does nothing.
    func cancelInflightWork()
}

// MARK: - SearchQueryTextInjectable

/// Opt-in protocol for pack config types that carry a `searchQueryText` field.
/// Used by the default `saveAnalysis` to inject the search query from WorkbenchFeatureStore.
protocol SearchQueryTextInjectable {
    var searchQueryText: String { get set }
}

@MainActor
protocol PackRestoreFailureReporting {
    var packRestoreErrorMessage: String? { get set }
}

// MARK: - Shared Pack Helpers
//
// Phase 6A: the six workflows persist an identical search/selection context and compute
// their display label with one of two structurally identical algorithms. These helpers
// give that duplicated logic a single implementation without touching any PackConfig
// schema, Codable shape, or restore sequencing.

/// Search/selection context persisted identically by every workflow's `buildPackConfig()`.
/// Centralizes the selected-ID sort so exactly one implementation exists.
@MainActor
struct AnalysisPackSearchContext {
    let cachedSearchResults: [WorkflowMeasurementSearchHit]
    let selectedSearchResultIDs: [String]

    init(cachedSearchResults: [WorkflowMeasurementSearchHit],
         selectionReading: (any SelectionReading)?,
         workflowID: String) {
        self.cachedSearchResults = cachedSearchResults
        self.selectedSearchResultIDs = (selectionReading?.selectedIDs(for: workflowID) ?? []).sorted()
    }
}

/// Common `autoPackLabel()` algorithm: sample/substrate, optionally suffixed with a device name.
/// Pass `device: nil` (or an empty string) for workflows whose result carries no device name
/// (AHE, RSM) to reproduce their sample-only fallback behavior exactly.
func analysisPackLabel(sampleBatchAndSubstrate: String?, device: String?, fallback: String) -> String {
    let sample = sampleBatchAndSubstrate ?? fallback
    guard let device, !device.isEmpty else { return sample }
    return "\(sample) \(device)"
}

// MARK: - Default Implementations

extension AnalysisPackProviding {

    var packInputFiles: [String] { cachedInputFiles }
    var packRTFilePath: String? { nil }
    var packSupported: Bool { true }
    var packUnsupportedMessage: String { "Analysis Pack is not supported for this input." }

    func cancelInflightWork() {}

    // MARK: - Computed

    var sourceFingerprint: String {
        AnalysisPack.makeFingerprint(inputFiles: packInputFiles, rtFilePath: packRTFilePath)
    }

    var matchingVaultPack: AnalysisPack? {
        guard packSupported, hasAnalysisResult, let vault else { return nil }
        return vault.pack(forWorkflow: workflowID, fingerprint: sourceFingerprint)
            ?? activePackID.flatMap { vault.get(id: $0) }
    }

    var hasUnsavedAnalysis: Bool {
        guard packSupported, hasAnalysisResult else { return false }
        guard let packID = activePackID, let vault, let pack = vault.get(id: packID) else {
            return true
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let cc = try? encoder.encode(buildPackConfig()),
              let cr = try? encoder.encode(buildPackResult()) else { return true }
        var current = cc; current.append(cr)
        var stored = pack.config; stored.append(pack.result)
        return SHA256.hash(data: current) != SHA256.hash(data: stored)
    }

    // MARK: - Save

    func saveAnalysis(searchQueryText: String = "") {
        guard packSupported else { analysisMessage = packUnsupportedMessage; return }
        guard let vault else { analysisMessage = "Vault not available."; return }
        guard hasAnalysisResult else { analysisMessage = "No analysis to save."; return }

        var config = buildPackConfig()
        if var injectable = config as? (any SearchQueryTextInjectable) {
            injectable.searchQueryText = searchQueryText
            // Safe: injectable was obtained from config (same concrete type).
            config = injectable as! PackConfig  // swiftlint:disable:this force_cast
        }
        let result = buildPackResult()
        let fp = sourceFingerprint

        let existing = vault.pack(forWorkflow: workflowID, fingerprint: fp)
            ?? activePackID.flatMap { vault.get(id: $0) }

        if let existing {
            do {
                var pack = existing
                let enc = JSONEncoder()
                enc.outputFormatting = .sortedKeys
                pack.config = try enc.encode(config)
                pack.result = try enc.encode(result)
                pack.filePaths = packInputFiles
                pack.sampleKeys = cachedSampleKeys
                pack.sourceFingerprint = fp
                vault.update(pack)
                activePackID = pack.id
                analysisMessage = "Updated: \(pack.label)"
            } catch {
                analysisMessage = "Save failed: \(error.localizedDescription)"
            }
        } else {
            do {
                let pack = try AnalysisPack(
                    label: autoPackLabel(),
                    workflowID: workflowID,
                    filePaths: packInputFiles,
                    sampleKeys: cachedSampleKeys,
                    sourceFingerprint: fp,
                    config: config,
                    result: result
                )
                vault.add(pack)
                activePackID = pack.id
                analysisMessage = "Analysis saved: \(pack.label)"
            } catch {
                analysisMessage = "Save failed: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Load

    func loadPack(id: AnalysisPack.ID,
                  restoreSearchState: @escaping ([WorkflowMeasurementSearchHit], String) -> Void,
                  seedSelection: @escaping (Set<String>, [WorkflowMeasurementSearchHit]) -> Void = { _, _ in }) {
        cancelInflightWork()
        guard let vault, let pack = vault.get(id: id) else {
            analysisMessage = "Pack not found."
            return
        }
        let config: PackConfig
        let result: PackResult
        do {
            config = try pack.decodeConfig(PackConfig.self)
            result = try pack.decodeResult(PackResult.self)
        } catch {
            analysisMessage = "Failed to decode pack data: \(error)"
            print("[SpinLab][Pack] Decode failed for \(id): \(error)")
            return
        }
        restoreFromPack(config: config, result: result, pack: pack,
                        restoreSearchState: restoreSearchState,
                        seedSelection: seedSelection)
        if let reporter = self as? any PackRestoreFailureReporting,
           let restoreError = reporter.packRestoreErrorMessage {
            activePackID = nil
            analysisMessage = restoreError
            return
        }
        // Re-assign after restore — some workflows clear activePackID inside runAnalysis.
        activePackID = id
        analysisMessage = "Loaded: \(pack.label)"
    }
}
