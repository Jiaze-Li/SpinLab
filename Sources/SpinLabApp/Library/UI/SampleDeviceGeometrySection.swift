import SwiftUI
import SpinLabCore

/// Detail-pane section (standard Library): the Sample's default dimensions and one row per device.
/// A device row leaves a value empty to use the default; a typed value is the device's own.
@MainActor
struct SampleDeviceGeometrySection: View {
    @AppContext private var appState: any LibraryAppContext
    let sample: LibrarySample

    private struct Row: Identifiable {
        let id = UUID()
        var angle = ""
        var number = ""
        var lxx = ""
        var lxy = ""
        var thickness = ""
    }

    @State private var defaults = Row()
    @State private var rows: [Row] = []
    @State private var errorMessage: String?

    private var canWrite: Bool {
        appState.library.canMutateLibraryDetailSelection && !LibraryWriteLease.shared.isReadOnly
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            Text("Devices").font(AppFontScale.groupHeader)
            Text("Dimensions are used when a device has no value of its own. Lxx and Lxy in µm, thickness in nm.")
                .font(.callout)
                .foregroundStyle(.secondary)
            header
            // The fields wrap: in one line they are wider than the Detail pane and stretch the whole column (#497).
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                Text("Default").font(.callout.weight(.semibold))
                FlowLayout(spacing: AppSpacing.sm) {
                    dimensionFields($defaults, inherited: nil)
                }
            }
            ForEach($rows) { $row in
                FlowLayout(spacing: AppSpacing.sm) {
                    field("Angle °", $row.angle, width: 64)
                    field("No.", $row.number, width: 48)
                    dimensionFields($row, inherited: defaults)
                    Button("Remove") { rows.removeAll { $0.id == row.id } }
                        .font(.callout)
                        .disabled(!canWrite)
                }
            }
            HStack(spacing: AppSpacing.sm) {
                Button("Add Device") { rows.append(Row()) }.font(.callout).disabled(!canWrite)
                    .workbenchProbed("library.deviceGeometry.add")
                Button("Save") { save() }.font(.callout).disabled(!canWrite)
                    .workbenchProbed("library.deviceGeometry.save")
            }
            if let errorMessage {
                Text(errorMessage).font(.callout).foregroundStyle(.red)
            }
        }
        .task(id: sample.id) { load() }
    }

    private var header: some View {
        Text("An empty field uses the default; a typed one is the device's own.")
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private func field(_ title: String, _ text: Binding<String>, width: CGFloat) -> some View {
        TextField(title, text: text)
            .textFieldStyle(.roundedBorder)
            .font(.callout)
            .frame(width: width)
            .disabled(!canWrite)
    }

    @ViewBuilder
    private func dimensionFields(_ row: Binding<Row>, inherited: Row?) -> some View {
        field(inherited.map { "Lxx \($0.lxx)" } ?? "Lxx", row.lxx, width: 84)
        field(inherited.map { "Lxy \($0.lxy)" } ?? "Lxy", row.lxy, width: 84)
        field(inherited.map { "d \($0.thickness)" } ?? "d", row.thickness, width: 84)
    }

    private static func text(_ value: Double?) -> String { value.map { $0.formatted(.number.grouping(.never)) } ?? "" }

    private func load() {
        errorMessage = nil
        let table = sample.deviceGeometry ?? SampleDeviceGeometry()
        defaults = Row(lxx: Self.text(table.defaults.lxxUm), lxy: Self.text(table.defaults.lxyUm), thickness: Self.text(table.defaults.thicknessNm))
        rows = table.devices.map {
            Row(
                angle: Self.text($0.angleDeg), number: $0.number.map(String.init) ?? "",
                lxx: Self.text($0.lxxUm), lxy: Self.text($0.lxyUm), thickness: Self.text($0.thicknessNm)
            )
        }
    }

    /// Empty = not set; anything else must be a number (checked again, with positivity, by the service).
    private func number(_ text: String) throws -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        guard let value = Double(trimmed) else { throw LibraryDeviceGeometryError.invalid("'\(trimmed)' is not a number") }
        return value
    }

    private func save() {
        errorMessage = nil
        guard let context = appState.libraryResultContext() else {
            errorMessage = "Library Root is not set."
            return
        }
        do {
            var table = SampleDeviceGeometry(defaults: .init(
                lxxUm: try number(defaults.lxx), lxyUm: try number(defaults.lxy), thicknessNm: try number(defaults.thickness)
            ))
            for row in rows {
                let number = row.number.trimmingCharacters(in: .whitespaces)
                guard number.isEmpty || Int(number) != nil else { throw LibraryDeviceGeometryError.invalid("'\(number)' is not a device number") }
                table.devices.append(.init(
                    angleDeg: try self.number(row.angle), number: Int(number),
                    lxxUm: try self.number(row.lxx), lxyUm: try self.number(row.lxy), thicknessNm: try self.number(row.thickness)
                ))
            }
            errorMessage = try context.service.setDeviceGeometry(table, expected: sample.deviceGeometry, sample: sample, rootURL: context.rootURL)
            appState.refreshLibraryAfterResultChange()
        } catch {
            errorMessage = error.localizedDescription
            appState.refreshLibraryAfterResultChange()
        }
    }
}
