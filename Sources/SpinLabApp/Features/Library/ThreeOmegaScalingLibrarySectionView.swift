import SwiftUI

/// 3ω Scaling Law run management: every saved Scaling Law fit result is
/// visible and independently deletable here, grouped by device/angle →
/// method → fit range (never collapsed down to just the latest run). A
/// separate Legacy / Unlinked / Incomplete section exposes anything the
/// shared run catalog could not safely reconstruct into a complete run.
struct ThreeOmegaScalingLibrarySectionView: View {
    let measurementData: WorkbenchMeasurementDataStore?
    /// Deletes one complete run given the exact set of backing recordIDs.
    var onDeleteRun: ((Set<String>) -> Void)? = nil
    /// Deletes one legacy/unlinked record group given its backing recordIDs.
    var onDeleteLegacy: ((Set<String>) -> Void)? = nil

    @State private var isExpanded = false
    @State private var expandedGroupIDs: Set<String> = []
    @State private var isLegacyExpanded = false

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .medium
        return f
    }()

    var body: some View {
        let sections = LibraryMeasurementDataPresenter.buildScalingRunSections(from: measurementData)
        if !sections.groups.isEmpty || !sections.legacy.isEmpty {
            DisclosureGroup(isExpanded: $isExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    if !sections.groups.isEmpty {
                        header
                        ForEach(sections.groups) { group in
                            groupRow(group)
                        }
                    }
                    if !sections.legacy.isEmpty {
                        legacySection(sections.legacy)
                    }
                }
                .padding(.top, 4)
            } label: {
                Text("3ω · Scaling Law")
                    .font(AppFontScale.sectionHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { isExpanded.toggle() }
            }
        }
    }

    // This section renders inside the Library detail sidebar, a narrow fixed-
    // width column — every row below uses a flexible leading label + trailing
    // Spacer + fixed-size trailing controls (never wide fixed-width columns)
    // so the delete affordance can never be pushed outside the visible width.
    private var header: some View {
        HStack(spacing: 6) {
            Text("Angle · Method · Range").font(.caption.weight(.semibold))
            Spacer(minLength: 4)
            Text("Runs").font(.caption.weight(.semibold))
        }
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func groupRow(_ group: ScalingRunGroup) -> some View {
        let isExpandedGroup = expandedGroupIDs.contains(group.id)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text([group.device, group.method, group.fitRange].map { $0.isEmpty ? "—" : $0 }.joined(separator: " · "))
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(group.runs.count)").font(.callout.weight(.semibold))
                if group.runs.count > 1 {
                    Image(systemName: isExpandedGroup ? "chevron.down" : "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let only = group.runs.first, let onDeleteRun {
                    Button(role: .destructive) { onDeleteRun(only.recordIDs) } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard group.runs.count > 1 else { return }
                if isExpandedGroup { expandedGroupIDs.remove(group.id) } else { expandedGroupIDs.insert(group.id) }
            }

            if isExpandedGroup {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(group.runs) { run in
                        runDetailRow(run)
                    }
                }
                .padding(.leading, 12)
            }
        }
    }

    private func runDetailRow(_ run: ScalingRunRow) -> some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(run.generatedAt.map { Self.timestampFormatter.string(from: $0) } ?? "—")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(String(run.runID.prefix(8)))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                Text("α = \(String(format: "%.4e", run.alpha))").font(.caption2.monospaced())
                Text("β = \(String(format: "%.4e", run.beta))").font(.caption2.monospaced())
                Text("R² = \(String(format: "%.4f", run.rSquared))").font(.caption2.monospaced())
            }
            Spacer(minLength: 4)
            if let onDeleteRun {
                Button(role: .destructive) { onDeleteRun(run.recordIDs) } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func legacySection(_ rows: [ScalingLegacyRow]) -> some View {
        DisclosureGroup(isExpanded: $isLegacyExpanded) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text([row.device, row.method, row.fitRange].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption)
                            Text("Missing: \(row.missingMetrics.joined(separator: ", "))")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        Spacer(minLength: 4)
                        if let onDeleteLegacy {
                            Button(role: .destructive) { onDeleteLegacy(row.recordIDs) } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .padding(.top, 4)
        } label: {
            Text("Legacy / Unlinked / Incomplete (\(rows.count))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                .contentShape(Rectangle())
                .onTapGesture { isLegacyExpanded.toggle() }
        }
    }
}
