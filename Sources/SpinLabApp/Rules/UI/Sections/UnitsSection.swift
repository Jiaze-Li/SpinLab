import SpinLabDomain
import SwiftUI

/// The `UnitBook`, shown read-only: it comes with the app and cannot be edited.
struct UnitsSection: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppSpacing.xl) {
                note("SpinLab reads every unit with this list. It comes with the app and cannot be edited.")
                group("Base units") {
                    ForEach(UnitBook.baseUnits) { entry in
                        row(entry.symbol, entry.name, entry.otherSpellings.joined(separator: ", "))
                    }
                }
                group("Prefixes") {
                    ForEach(UnitBook.prefixes) { prefix in
                        row(prefix.symbol, prefix.name, "10\(Self.superscript(prefix.tenExponent))")
                    }
                    note("Prefix case matters: m is milli, M is mega. Only base units take a prefix.")
                }
                group("Conventions") {
                    ForEach(UnitBook.conventions) { entry in
                        row(entry.symbol, entry.name, entry.definition ?? "")
                    }
                    note("In a filename, a number followed by a bare k is kelvin (300k = 300 K).")
                }
                group("Compound units") {
                    note("Combine units with ·, * or a space; write powers as ⁻² or ^-2; / divides by the unit after it. Example: mΩ·μm³·V⁻². Units convert when they measure the same thing. A factor such as 10⁻² belongs to the number, not to the unit.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppSpacing.xl)
        }
    }

    private static func superscript(_ exponent: Int) -> String {
        let digits: [Character: Character] = ["-": "⁻", "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
                                              "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹"]
        return String(String(exponent).map { digits[$0] ?? $0 })
    }

    private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            Text(title).font(AppFontScale.groupHeader)
            content()
        }
    }

    private func row(_ symbol: String, _ name: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.md) {
            Text(symbol).font(.body.monospaced()).frame(width: 48, alignment: .leading)
            Text(name).font(.body).frame(width: 140, alignment: .leading)
            Text(detail).font(.body).foregroundStyle(.secondary)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.body)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
