import Foundation

/// ruleRef grammar factory (s2 provenance schema §1.1)
/// Format: rule:<namespace>.<path><locator>
/// Locator: #<index> (array, 0-based) | @<key> (dict key) | .default (no explicit match)
package enum RuleRef {

    // MARK: - sampleId namespace

    package static func sampleIdBatchPrefix(index: Int) -> String {
        "rule:sampleId.batchPrefixes#\(index)"
    }

    package static func sampleIdPattern(index: Int) -> String {
        "rule:sampleId.patterns#\(index)"
    }

    // MARK: - condition namespace

    package static func conditionRule(id: String, ruleIndex: Int) -> String {
        "rule:condition.\(id).rules#\(ruleIndex)"
    }

    // MARK: - substrate namespace

    package static func substrateMaterial(index: Int) -> String {
        "rule:substrate.materials#\(index)"
    }

    package static func substrateOrientation(index: Int) -> String {
        "rule:substrate.orientations#\(index)"
    }

    package static func substrateTreatment(index: Int) -> String {
        "rule:substrate.treatments#\(index)"
    }

    // MARK: - channel namespace

    package static func channelAlias(normalizedKey: String) -> String {
        "rule:channel.aliases@\(sanitizeKey(normalizedKey))"
    }

    // MARK: - measurementName / measurementTag namespaces

    package static func measurementNameRule(index: Int) -> String {
        "rule:measurementName.rules#\(index)"
    }

    package static func measurementTagRule(index: Int) -> String {
        "rule:measurementTag.rules#\(index)"
    }

    // MARK: - fallback / migration namespaces

    package static func fallback(fieldPath: String) -> String {
        "rule:fallback.\(fieldPath).default"
    }

    package static func migrationV1(fieldPath: String) -> String {
        "rule:migration.v1.\(fieldPath).default"
    }

    // MARK: - @key length guard (spec §1.1: ≤160 chars; truncate + 8-char hex hash suffix)

    private static func sanitizeKey(_ key: String) -> String {
        guard key.count > 160 else { return key }
        let prefix = String(key.prefix(152))
        // FNV-1a 32-bit: deterministic across process restarts (unlike hashValue)
        var hash: UInt32 = 2166136261
        for byte in key.utf8 {
            hash ^= UInt32(byte)
            hash &*= 16777619
        }
        return "\(prefix)\(String(format: "%08x", hash))"
    }
}
