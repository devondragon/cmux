import SwiftUI

/// One group in the saved workspace group picker.
struct SavedWorkspaceGroupPickerRowView: View {
    static let columnSpacing: CGFloat = 12
    // The widest text in any language: Spanish for the count, German for the date.
    static let countWidth: CGFloat = 146
    static let dateWidth: CGFloat = 278

    let row: SavedWorkspaceGroupPickerRow

    var body: some View {
        HStack(spacing: Self.columnSpacing) {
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
                    .frame(minWidth: Self.countWidth, alignment: .leading)
                }
                if let stateText {
                    Text(stateText)
                        .frame(minWidth: Self.dateWidth, alignment: .leading)
                }
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// Says that the group is open, or when it was closed.
    var stateText: String? {
        row.isOpen ? String(localized: "savedWorkspaceGroups.picker.open", defaultValue: "Open") : row.closedText
    }

    private var title: String {
        row.name ?? String(localized: "savedWorkspaceGroups.picker.unreadable", defaultValue: "Can't be read")
    }
}
