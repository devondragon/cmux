import Foundation

/// Where one tab of a captured group is.
///
/// A tab in a workspace's Dock can have the same id as one in its panes, so the
/// id alone does not name a tab.
struct SavedWorkspaceGroupTab: Hashable, Encodable, Sendable {
    let workspaceStableId: UUID
    let isInDock: Bool
    let panelId: UUID
}
