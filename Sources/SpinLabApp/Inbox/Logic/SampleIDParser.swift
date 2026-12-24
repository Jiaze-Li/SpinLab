import Foundation

/// Reads the sample ID a file name states, for files whose parsed hints carry none.
enum SampleIDParser {
    private static let ruleProvider: any SpinLabRuleProviding = SpinLabRuleProvider.shared

    static func extractSampleID(fromFilename filename: String) -> String? {
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let tokens = tokenize(stem, separators: ruleProvider.ruleSet().tokenization.separators)
        return extractSampleIDs(fromTokens: tokens).first
    }

    static func extractSampleIDs(fromTokens tokens: [String]) -> [String] {
        ruleProvider.ruleSet().sampleIDs(from: tokens)
    }

    private static func tokenize(_ value: String, separators: String) -> [String] {
        value
            .split(whereSeparator: { separators.contains($0) })
            .map(String.init)
            .filter { !$0.isEmpty }
    }
}
