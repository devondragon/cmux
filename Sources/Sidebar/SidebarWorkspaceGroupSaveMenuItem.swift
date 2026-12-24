import SwiftUI

/// Fork: Save Group in a group header's context menu, if the group is not saved.
///
/// The AppKit list builds its own menu item and shares the title.
struct SidebarWorkspaceGroupSaveMenuItem: View {
    /// Read in `body`, which first runs when the menu opens. SwiftUI keeps the menu
    /// for the next time, so what this reads must be observable. The row itself
    /// must not read it, or every save of a group would redraw rows.
    let canSave: () -> Bool
    let onSave: () -> Void

    var body: some View {
        if canSave() { Button(Self.title, action: onSave) }
    }

    static var title: String {
        String(localized: "workspaceGroup.contextMenu.save", defaultValue: "Save Group")
    }
}
