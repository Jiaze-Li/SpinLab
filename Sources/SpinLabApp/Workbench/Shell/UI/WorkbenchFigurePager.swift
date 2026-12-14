import SwiftUI

/// Up/down paging through a figure set (one figure per selected file). Hidden for a single figure.
struct WorkbenchFigurePager: View {
    let store: any WorkbenchFigurePaging

    var body: some View {
        if store.figurePageCount > 1 {
            HStack(spacing: AppSpacing.sm) {
                stepButton("chevron.up", by: -1, help: "Previous figure", id: "workbench.figurePager.previous")
                stepButton("chevron.down", by: 1, help: "Next figure", id: "workbench.figurePager.next")
                Text("Figure \(store.figurePageIndex + 1) of \(store.figurePageCount)")
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .accessibilityIdentifier("workbench.figurePager.position")
                Text(store.figurePageLabel)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(store.figurePageLabel)
                Spacer()
            }
        }
    }

    private func stepButton(_ symbol: String, by step: Int, help: String, id: String) -> some View {
        let target = store.figurePageIndex + step
        return Button {
            store.showFigurePage(target)
        } label: {
            Image(systemName: symbol)
        }
        .buttonStyle(.bordered)
        .disabled(!store.canChangeFigurePage || !(0..<store.figurePageCount).contains(target))
        .help(help)
        .accessibilityLabel(help)
        .accessibilityIdentifier(id)
    }
}
