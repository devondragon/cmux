import Foundation

/// One saved group as the picker shows it.
struct SavedWorkspaceGroupPickerRow: Identifiable, Equatable, Sendable {
    /// One workspace of the group, listed when the group is expanded.
    struct WorkspaceLine: Identifiable, Equatable, Sendable {
        /// The workspace's position in the group.
        let id: Int
        let name: String
        let tabCount: Int
    }

    let id: UUID
    /// The group's name, or `nil` when its file cannot be read.
    let name: String?
    /// The group's workspaces in saved order, or `nil` when its file cannot be read.
    let workspaces: [WorkspaceLine]?
    /// When the group was closed, for example "Closed Friday at 8:45 PM".
    let closedText: String?
    /// Whether the group is open in a window. The view then says so in place of ``closedText``.
    let isOpen: Bool

    var isReadable: Bool { name != nil }
    var workspaceCount: Int? { workspaces?.count }
}
