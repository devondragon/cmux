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
}
