import SwiftUI

/// The 3ω facts of one Sample inside its Measurements overview row: what is measured, what α/β would
/// still read, and options for the next measurement with their basis. Display only; nothing here acts.
struct WorkbenchThreeOmegaCoverageView: View {
    let coverage: ThreeOmegaCoverageFacts
    @State private var isExpanded: Bool

    init(coverage: ThreeOmegaCoverageFacts, startsExpanded: Bool = false) {
        self.coverage = coverage
        _isExpanded = State(initialValue: startsExpanded)
    }

    private var text: ThreeOmegaCoverageText { ThreeOmegaCoverageText(coverage) }

    private var summaryText: String {
        let temperatures = Set(coverage.devices.flatMap { $0.temperatures.map(\.kelvin) }).count
        return "\(coverage.devices.count) device(s) · \(temperatures) temperature(s) · \(coverage.fieldSweepCount) file(s)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            CollapsibleSectionHeader(title: "3ω coverage", isExpanded: $isExpanded, titleFont: WorkbenchUIStyle.minimumReadableFont) {
                Text(summaryText)
                    .font(WorkbenchUIStyle.minimumReadableFont)
                    .foregroundStyle(WorkbenchUIStyle.secondaryTextColor)
            }
            .accessibilityIdentifier("workbench.measurements.coverage.\(coverage.sampleKey)")
            if isExpanded {
                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                    ForEach(text.facts) { line in
                        (Text(line.title + ": ").foregroundStyle(WorkbenchUIStyle.secondaryTextColor) + Text(line.text))
                            .font(WorkbenchUIStyle.minimumReadableFont)
                            .foregroundStyle(WorkbenchUIStyle.primaryTextColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !text.hints.isEmpty {
                        Text("Options from existing data (not conclusions)")
                            .font(WorkbenchUIStyle.minimumReadableFont.weight(.medium))
                            .foregroundStyle(WorkbenchUIStyle.secondaryTextColor)
                            .padding(.top, AppSpacing.xs)
                        ForEach(Array(text.hints.enumerated()), id: \.offset) { _, hint in
                            Text(hint)
                                .font(WorkbenchUIStyle.minimumReadableFont)
                                .foregroundStyle(WorkbenchUIStyle.primaryTextColor)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.leading, CollapsibleSectionHeader<EmptyView>.contentIndent)
                .accessibilityIdentifier("workbench.measurements.coverage.facts.\(coverage.sampleKey)")
            }
        }
    }
}
