import SwiftUI

/// One line of the saved workspace group picker.
struct SavedWorkspaceGroupPickerRowView: View {
    let row: SavedWorkspaceGroupPickerRow

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .italic(!row.isReadable)
                .foregroundStyle(row.isReadable ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(title)
            Group {
                if let count = row.workspaceCount {
                    Text(String(
                        localized: "savedWorkspaceGroups.picker.workspaceCount",
                        defaultValue: "\(count) workspaces"
                    ))
                    .frame(minWidth: 130, alignment: .leading)
                }
                if let closedText = row.closedText {
                    Text(closedText)
                        .frame(minWidth: 194, alignment: .leading)
                }
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        row.name ?? String(localized: "savedWorkspaceGroups.picker.unreadable", defaultValue: "Can't be read")
    }
}
