import Foundation
import SpinLabScreening

/// A screening run as one page to read: the question, the matches with their numbers and figures, and every other Sample with
/// the reason. It shows what the report holds and decides nothing. A figure is described in words, so that copied text holds no long id.
enum ScreeningPage {
    static func html(_ report: ScreeningReport) -> String {
        """
        <!DOCTYPE html>
        <html lang="en"><head><meta charset="utf-8"><title>\(safe(report.id))</title><style>
        :root { color-scheme: light dark } body { font: 15px/1.5 -apple-system, sans-serif; max-width: 1000px; margin: 2em auto; padding: 0 1em }
        caption { text-align: left; white-space: nowrap } table { border-collapse: collapse; margin: .5em 0 } td, th { border: 1px solid #8886; padding: .25em .7em; text-align: left }
        code { font-size: 14px } img { width: 32%; min-width: 260px; background: #fff } .why { margin: .2em 0 } summary { cursor: pointer }
        details[open] { margin-bottom: 1.5em } details details { margin: .6em 0 }
        details[open] > summary { border-bottom: 1px solid #8886; padding-bottom: .3em }
        .counter { border-left: .2em solid #c88829; padding-left: .6em }
        </style></head><body>
        <h1>Screening \(safe(report.id))</h1>
        <p><code>\(safe(report.question))</code></p>
        <ul>\(report.conditions.map { "<li><code>\(safe($0))</code></li>" }.joined())</ul>
        <p>Compared only within \(safe(report.comparedWithin)). \(report.datasets.count) Datasets, \(report.counts["samples"] ?? 0) Samples.</p>
        \(report.notes.map { "<p>\(safe($0))</p>" }.joined())
        <h2>Matches (\(report.matches.count))</h2>
        \(report.matches.map { sample($0, open: true) }.joined(separator: "\n"))
        <h2>Cannot be judged (\(report.cannotJudge.count))</h2>
        \(report.cannotJudge.map { sample($0, open: false) }.joined(separator: "\n"))
        <h2>Not matching (\(report.nonMatches.count))</h2>
        \(report.nonMatches.map { sample($0, open: false) }.joined(separator: "\n"))
        </body></html>
        """
    }

    private static func sample(_ result: ScreeningSampleResult, open: Bool) -> String {
        let matches = result.groups.filter { $0.verdict == .yes }
        let others = result.groups.filter { $0.verdict != .yes }
        let counterexamples = others.filter { $0.verdict == .no }
        let warning = matches.isEmpty || counterexamples.isEmpty ? "" :
            "<p class=\"counter\">Did not match at \(counterexamples.map { safe(ScreeningEngine.place($0)) }.joined(separator: " · ")).</p>"
        let records = others.isEmpty ? "" : """
        <details><summary>Measurement records (\(others.count))</summary>
        \(others.map(table).joined(separator: "\n"))
        </details>
        """
        let reasons = matches.isEmpty ? result.because.map { "<p class=\"why\">\(safe($0))</p>" }.joined() : ""
        let scoreLabel = result.score.map { String(format: " · score %.1f/100", $0) } ?? ""
        let bucketLabel = result.bucket.map { " · \($0.rawValue)" } ?? ""
        return """
        <details\(open ? " open" : "")><summary><b>\(safe(result.sample))</b> \(safe(result.substrate)), \(result.angles) angles, \(result.anglesRepeated) of them repeated\(safe(scoreLabel))\(safe(bucketLabel))</summary>
        \(reasons)\((result.caveats ?? []).map { "<p class=\"counter\">\(safe($0))</p>" }.joined())
        \(matches.map(table).joined(separator: "\n"))
        \(warning)
        \(records)
        </details>
        """
    }

    private static func table(_ group: ScreeningSampleResult.Group) -> String {
        let (harmonics, rows) = ScreeningTable.rows(group)
        let answer = group.verdict == .yes
            ? group.findings.map(\.because).joined(separator: " · ")
            : group.verdict == .no ? "does not match" : "cannot be judged"
        return """
        <p class="why"><strong>\(safe(ScreeningEngine.place(group)))</strong> · \(safe(answer))</p>
        <table><caption>R_AHE in Ω (V_AHE / I)</caption><tr><th>Angle</th>\(harmonics.map { "<th>\($0)ω</th>" }.joined())</tr>
        \(rows.map { row in "<tr><td>\(safe(row.angle))</td>\(row.cells.map { "<td>\(safe($0))</td>" }.joined())</tr>" }.joined(separator: "\n"))
        </table>\(group.figures.map { "<a href=\"\(safe($0))\"><img src=\"\(safe($0))\" alt=\"SpinLab loop figure\"></a>" }.joined())
        """
    }

    private static func safe(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
