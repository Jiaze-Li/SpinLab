import Foundation
import SpinLabDomain

/// Single source of truth for measured test kind, rotation plane, channel geometry, and filename temperature parsing.
enum WebLibraryMeasuredKind {
    private static let bySweep: [String: String] = [
        "temperature": "RT",
        "angle": "rotation",
        "current": "IV",
        "position": "AFM",
        "reciprocal": "RSM",
    ]
    private static let byMethod: [String: String] = [
        "rt": "RT",
        "xy": "rotation",
        "yz": "rotation",
        "xz": "rotation",
        "iv": "IV",
        "ahe": "AHE",
        "3w": "AHE",
        "2w": "AHE",
        "mr": "MR",
        "afm": "AFM",
        "rsm": "RSM",
    ]
    private static let geometryMap: [String: String] = ["rxy": "AHE", "rxx": "MR"]

    private static let wordRegex = try! NSRegularExpression(
        pattern: #"(?<![a-z0-9])(rxx|rxy)(?![a-z0-9])"#,
        options: [.caseInsensitive]
    )
    private static let channelRegex = try! NSRegularExpression(
        pattern: #"(?<![a-z0-9])ch(\d)(?![0-9])"#,
        options: [.caseInsensitive]
    )
    private static let planeRegex = try! NSRegularExpression(
        pattern: #"(?<![a-z0-9])(xy|yz|xz)(?![a-z0-9])"#,
        options: [.caseInsensitive]
    )
    private static let bridgeRegex = try! NSRegularExpression(
        pattern: #"^Bridge (\d)$"#
    )
    private static let tempTokenTRegex = try! NSRegularExpression(
        pattern: #"(?:^|[_\s-])T[_\s=]+(\d+(?:\.\d+)?)\s*K(?:$|[_\s.-])"#,
        options: [.caseInsensitive]
    )
    private static let tempTokenBareRegex = try! NSRegularExpression(
        pattern: #"(?:^|[_\s-])(\d+(?:\.\d+)?)\s*K(?:$|[_\s.-])"#,
        options: [.caseInsensitive]
    )

    /// Explicit rotation plane (`XY`, `YZ`, `XZ`) from method or file name; nil when absent.
    static func rotationPlane(method: String?, fileName: String?) -> String? {
        for source in [method, fileName] {
            let text = (source ?? "").replacingOccurrences(of: "_", with: " ")
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = planeRegex.firstMatch(in: text, range: range),
               let r = Range(match.range(at: 1), in: text) {
                return text[r].uppercased()
            }
        }
        return nil
    }

    /// `rxx` or `rxy` written for the channel of this signal, or once for the whole file; nil when absent or ambiguous.
    static func channelGeometry(fileName: String, signal: String) -> String? {
        let text = fileName.replacingOccurrences(of: "_", with: " ")
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        let words = wordRegex.matches(in: text, range: fullRange)
        let channels = channelRegex.matches(in: text, range: fullRange)
        if words.count == 1 {
            let wordStart = words[0].range.location
            let immediatelyPrecededByChannel = channels.contains { ch in
                let chEnd = ch.range.location + ch.range.length
                guard chEnd <= wordStart else { return false }
                let between = nsText.substring(with: NSRange(location: chEnd, length: wordStart - chEnd))
                return between.trimmingCharacters(in: CharacterSet(charactersIn: " -")).isEmpty
            }
            if !immediatelyPrecededByChannel {
                return nsText.substring(with: words[0].range(at: 1)).lowercased()
            }
        }
        let sigRange = NSRange(signal.startIndex..<signal.endIndex, in: signal)
        guard let bridgeMatch = bridgeRegex.firstMatch(in: signal, range: sigRange),
              let bRange = Range(bridgeMatch.range(at: 1), in: signal) else {
            return nil
        }
        let bridgeNum = String(signal[bRange])
        var own: Set<String> = []
        for (idx, ch) in channels.enumerated() {
            guard nsText.substring(with: ch.range(at: 1)) == bridgeNum else { continue }
            let start = ch.range.location + ch.range.length
            let end = idx + 1 < channels.count ? channels[idx + 1].range.location : nsText.length
            for w in words where w.range.location >= start && w.range.location < end {
                own.insert(nsText.substring(with: w.range(at: 1)).lowercased())
            }
        }
        return own.count == 1 ? own.first : nil
    }

    /// The test name determined solely by the sweep axis and explicit labels; nil when unknown or ambiguous.
    static func measuredKind(method: String?, xQuantity: String?, fileName: String?, signal: String?) -> String? {
        if let swept = xQuantity, let mapped = bySweep[swept] {
            return mapped
        }
        guard xQuantity == "field" else { return nil }
        let labelled = method.flatMap { byMethod[$0.lowercased()] }
        let fromFile = channelGeometry(fileName: fileName ?? "", signal: signal ?? "").flatMap { geometryMap[$0] }
        var stated: Set<String> = []
        if let labelled, labelled == "AHE" || labelled == "MR" { stated.insert(labelled) }
        if let fromFile, fromFile == "AHE" || fromFile == "MR" { stated.insert(fromFile) }
        return stated.count == 1 ? stated.first : nil
    }

    /// Extracts an explicit Kelvin temperature token from a measurement filename, or nil.
    static func temperatureFromFilename(_ fileName: String?) -> Double? {
        guard let fileName, !fileName.isEmpty else { return nil }
        let range = NSRange(fileName.startIndex..<fileName.endIndex, in: fileName)
        for regex in [tempTokenTRegex, tempTokenBareRegex] {
            if let match = regex.firstMatch(in: fileName, range: range),
               let r = Range(match.range(at: 1), in: fileName),
               let value = Double(fileName[r]),
               value.isFinite, value >= 0 {
                return value
            }
        }
        return nil
    }

    /// Whether a plot shows the carrying signal component for its harmonic (or AFM height image).
    static func isSignalComponent(harmonic: Int?, component: String?, signal: String?, test: String?) -> Bool {
        if test == "AFM" {
            return (signal ?? "height").lowercased().hasPrefix("height")
        }
        guard let component else { return true }
        let norm = component.lowercased()
        guard let harmonic, [1, 2, 3].contains(harmonic) else { return true }
        return SignalComponent.carrying(harmonic: harmonic).rawValue == norm
    }

    /// Whether a plot only accompanies the carrying signal component of the same harmonic in the same file.
    static func isBesidePlot(
        plotHarmonic: Int?,
        plotComponent: String?,
        plotSignal: String?,
        test: String?,
        siblingPlots: [(harmonic: Int?, component: String?, signal: String?)]
    ) -> Bool {
        if isSignalComponent(harmonic: plotHarmonic, component: plotComponent, signal: plotSignal, test: test) {
            return false
        }
        return siblingPlots.contains { other in
            other.harmonic == plotHarmonic
                && isSignalComponent(harmonic: other.harmonic, component: other.component, signal: other.signal, test: test)
        }
    }
}
