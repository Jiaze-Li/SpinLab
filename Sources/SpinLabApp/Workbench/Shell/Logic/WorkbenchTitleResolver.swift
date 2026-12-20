import Foundation
import SpinLabDomain

/// Resolves a title template string by substituting #token placeholders.
/// Shared by all workflow renderers (3ω, AHE, etc.).
///
/// Tokens: #tab, #device, #sample, #method, plus any numericDisplay keys (#氧压, #能量, etc.)
/// Unresolved tokens are silently removed. Extra whitespace is collapsed.
struct WorkbenchTitleResolver {

    /// Builds the `#token` dictionary for a measurement hit: its sample label,
    /// its numeric template values (overriding `"sample"` when present), and its
    /// non-empty test temperature (`"测试温度"`, overriding `numericDisplay` when present).
    static func tokens(hit: WorkflowMeasurementSearchHit, numericDisplay: [String: String]) -> [String: String] {
        var tokens: [String: String] = ["sample": hit.sampleBatchAndSubstrate]
        for (key, value) in numericDisplay { tokens[key] = value }
        if let testTemp = hit.conditions["temperature"], !testTemp.isEmpty { tokens["测试温度"] = testTemp }
        return tokens
    }

    static func resolve(template: String, tokens: [String: String]) -> String {
        var result = template
        for (key, value) in tokens {
            result = result.replacingOccurrences(of: "#\(key)", with: value)
        }
        result = result.replacingOccurrences(of: "#\\S+", with: "", options: .regularExpression)
        return result.split(separator: " ").joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
