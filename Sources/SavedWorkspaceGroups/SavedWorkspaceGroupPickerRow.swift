import Foundation

/// One saved group as the picker shows it.
struct SavedWorkspaceGroupPickerRow: Identifiable, Equatable, Sendable {
    let id: UUID
    /// The group's name, or `nil` when its file cannot be read.
    let name: String?
    let workspaceCount: Int?
    /// When the group was closed, for example "Closed Friday".
    let closedText: String?

    var isReadable: Bool { name != nil }
}
