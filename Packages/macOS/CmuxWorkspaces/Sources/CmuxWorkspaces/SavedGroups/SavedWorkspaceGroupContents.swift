public import Foundation

/// The contents of a saved group file, as far as ``SavedWorkspaceGroupStore`` has to understand them.
public protocol SavedWorkspaceGroupContents: Codable, Sendable {
    /// Returns whether these contents hold the group with this id and no other.
    ///
    /// The store treats a file whose contents belong to another group as
    /// unreadable, so it is never opened or replaced as if it were this one.
    ///
    /// - Parameter id: The id in the file's name.
    func describesGroup(_ id: UUID) -> Bool

    /// One summary for each saved workspace, in saved order.
    ///
    /// The store keeps these for its list and lets go of the contents.
    var workspaceSummaries: [SavedWorkspaceSummary] { get }

    /// The group on another Mac that this group follows, or `nil` for an ordinary group.
    ///
    /// It is `nil` unless a type says otherwise.
    var followedGroup: FollowedGroup? { get }
}

extension SavedWorkspaceGroupContents {
    /// Contents that know nothing about following belong to an ordinary group.
    public var followedGroup: FollowedGroup? { nil }
}
