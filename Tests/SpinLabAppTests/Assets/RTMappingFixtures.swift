import Foundation
import Testing
@testable import SpinLabApp

/// Synthetic RT files in the verified real layouts (column names only; every number is invented),
/// and the RT Mapping Book shipped for review in `docs/architecture/spinlab/rules/`.
enum RTFixtures {
    static var defaultBookURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/architecture/spinlab/rules/measurement_mappings.default.json")
    }

    static func defaultBookText() throws -> String { try String(contentsOf: defaultBookURL, encoding: .utf8) }

    static func makeEnv(enabled: Set<String> = ["RT"]) throws -> P2a.Env {
        let e = try P2a.makeEnv(enabled: enabled)
        try P2a.writeBook(e, defaultBookText())
        return e
    }

    /// The 41 columns of the PPMS Resistivity option export.
    static func ppmsHeader(resistivityUnit: String = "Ohm") -> [String] {
        var names = ["Comment", "Time Stamp (sec)", "Status (code)", "Temperature (K)", "Magnetic Field (Oe)", "Sample Position (deg)"]
        for bridge in 1...4 { names += ["Bridge \(bridge) Resistivity (\(resistivityUnit))", "Bridge \(bridge) Excitation (uA)"] }
        names += (1...4).map { "Bridge \($0) Std. Dev. (\(resistivityUnit))" }
        names.append("Number of Readings")
        names += (1...4).map { "Bridge \($0) Resistance (Ohms)" }
        names += ["Signal 1 Vin (V)", "Signal 2 Vin (V)", "Digital Inputs (code)", "Drive 1 Iout (mA)", "Drive 1 Ipower (watts)",
                  "Drive 2 Iout (mA)", "Drive 2 Ipower (watts)", "Pressure ()"]
        names += (20...29).map { "Map \($0) ()" }
        return names
    }

    /// `resistance[b]` / `excitation[b]` are the cells of bridge `b`; absent bridges stay empty.
    /// Rows end after the last bridge resistance, as the real export omits trailing empty fields.
    static func ppms(
        temperature: [String] = ["300", "10", "150"],
        resistance: [Int: [String]] = [1: ["1", "2", "3"], 2: ["120.5", "45.25", "80"], 3: ["7", "8", "9"]],
        excitation: [Int: [String]] = [1: ["999", "999", "999"], 2: ["99.9", "99.9", "95"], 3: ["5", "5", "5"]],
        resistivityUnit: String = "Ohm", extraColumns: [String] = []
    ) -> Data {
        let header = ppmsHeader(resistivityUnit: resistivityUnit) + extraColumns
        var lines = ["[Header]", "BYAPP, Resistivity, 2.1, 1.0", "[Data]", header.joined(separator: ",")]
        for row in temperature.indices {
            var cells = Array(repeating: "", count: 23) + extraColumns.map { _ in "1" }
            cells[1] = String(row + 1)
            cells[3] = temperature[row]
            cells[4] = "0"
            for bridge in 1...4 {
                cells[7 + (bridge - 1) * 2] = excitation[bridge]?[row] ?? ""
                cells[19 + bridge - 1] = resistance[bridge]?[row] ?? ""
            }
            lines.append(cells.joined(separator: ","))
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    static let lvmHeaderLine = "Temp 1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H "
        + "Frequency_after is zurich Temp1st X 1st Y 1st R 1st Theta 2nd X 2nd Y 2nd R 2nd Theta 1st R_H"

    /// Column 0 temperature (K), column 1 in-phase voltage (V rms), column 9 resistance (ohm).
    static func lvm(
        temperature: [String] = ["300", "10", "150"], resistance: [String] = ["120.5", "45.25", "80"], width: Int = 11
    ) -> Data {
        var lines = [lvmHeaderLine, " ", " "]
        for row in temperature.indices {
            var cells = Array(repeating: "0", count: width)
            cells[0] = temperature[row]
            cells[1] = "0.01"
            cells[9] = resistance[row]
            cells[width - 1] = "317.2"
            lines.append(cells.joined(separator: "\t"))
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }
}
