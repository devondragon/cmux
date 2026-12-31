public import Foundation

/// One row of the saved workspace group list.
///
/// A file that is damaged, or was written in a newer format, still gets a row
/// so it can be shown and deleted.
public struct SavedWorkspaceGroupListing: Sendable, Equatable, Identifiable {
    /// The saved group's id, taken from the file name.
    public let id: UUID
    /// The group's name, or `nil` when the file cannot be read.
    public let name: String?
    /// How many workspaces the group holds, or `nil` when the file cannot be read.
    public let workspaceCount: Int?
    /// The group's workspaces in saved order. Empty when the file cannot be read.
    public let workspaces: [SavedWorkspaceSummary]
    /// When the group was saved. For an unreadable file this is the file's
    /// modification date.
    public let savedAt: Date
    /// Whether this build can open the file.
    public let isReadable: Bool
    /// The version of the file that this row describes, or `nil` if it could not be determined.
    public let revision: SavedWorkspaceGroupRevision?
    /// The group on another Mac that the saved group follows, or `nil` for an
    /// ordinary group or when the file cannot be read.
    public let followedGroup: FollowedGroup?
}
