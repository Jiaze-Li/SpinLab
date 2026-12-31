import CryptoKit
import Foundation

private struct CanonicalChartSourceIdentityPayload: Codable {
    var workflowID: String
    var inputFiles: [String]
    var semanticParams: [String: String]
}

enum WorkbenchChartIdentity {
    /// Identity of the analyzed source input, independent of display-only axis labels.
    static func makeSourceIdentityKey(
        workflowID: String,
        inputFiles: [String],
        semanticParams: [String: String]
    ) -> String {
        let canonicalInput = CanonicalChartSourceIdentityPayload(
            workflowID: normalizeToken(workflowID),
            inputFiles: normalizePaths(inputFiles),
            semanticParams: normalizeDictionary(semanticParams)
        )
        return "source_\(hashHex(for: canonicalInput))"
    }
}

private func normalizeToken(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
}

private func normalizeDictionary(_ value: [String: String]) -> [String: String] {
    value.reduce(into: [:]) { partial, entry in
        partial[normalizeToken(entry.key)] = normalizeToken(entry.value)
    }
}

private func normalizePaths(_ paths: [String]) -> [String] {
    let normalized = paths
        .map { normalizePath($0) }
        .filter { !$0.isEmpty }
    return Array(Set(normalized)).sorted()
}

private func normalizePath(_ value: String) -> String {
    value
        .replacingOccurrences(of: "\\", with: "/")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
}

private func hashHex<T: Encodable>(for value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = (try? encoder.encode(value)) ?? Data()
    let digest = SHA256.hash(data: data)
    return digest.map { String(format: "%02x", $0) }.joined()
}
