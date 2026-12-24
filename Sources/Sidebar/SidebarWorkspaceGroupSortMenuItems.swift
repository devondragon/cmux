import SwiftUI

/// Fork: the two sort items in a group header's context menu.
///
/// The AppKit list builds its own menu items and shares the titles.
struct SidebarWorkspaceGroupSortMenuItems: View {
    /// Whether the group has two workspaces besides its header to sort.
    let canSort: Bool
    let keepsSorted: Bool
    let onSort: () -> Void
    let onToggleKeepsSorted: () -> Void

    var body: some View {
        Button(Self.sortTitle, action: onSort)
            .disabled(!canSort)
        Toggle(Self.keepSortedTitle, isOn: Binding(get: { keepsSorted }, set: { _ in onToggleKeepsSorted() }))
    }

    static var sortTitle: String {
        String(localized: "workspaceGroup.contextMenu.sortByName", defaultValue: "Sort Workspaces by Name")
    }

    static var keepSortedTitle: String {
        String(localized: "workspaceGroup.contextMenu.keepSortedByName", defaultValue: "Keep Sorted by Name")
    }
}
