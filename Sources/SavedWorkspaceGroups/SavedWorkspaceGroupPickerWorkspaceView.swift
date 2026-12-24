import SwiftUI

/// One workspace of an expanded group in the saved workspace group picker.
struct SavedWorkspaceGroupPickerWorkspaceView: View {
    private typealias Row = SavedWorkspaceGroupPickerRowView

    let workspace: SavedWorkspaceGroupPickerRow.WorkspaceLine

    var body: some View {
        HStack(spacing: Row.columnSpacing) {
            Text(workspace.name)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(workspace.name)
            Text(tabCountText)
                .lineLimit(1)
                .fixedSize()
                // Below the group's workspace count, with nothing below its date.
                .frame(minWidth: Row.countWidth + Row.columnSpacing + Row.dateWidth, alignment: .leading)
        }
        .foregroundStyle(.secondary)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    var tabCountText: String {
        String(localized: "savedWorkspaceGroups.picker.tabCount", defaultValue: "\(workspace.tabCount) tabs")
    }
}
