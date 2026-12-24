public import Foundation

/// The contents of one saved workspace group file.
///
/// The store is generic over `Snapshot` so this package does not depend on the
/// app's layout snapshot types. The snapshot is written and read back
/// unchanged.
public struct SavedWorkspaceGroup<Snapshot: Codable & Sendable>: Codable, Sendable, Identifiable {
    /// The file format this build writes, and the only one it reads.
    public static var currentFormatVersion: Int { 1 }

    /// The file format the value was written in.
    public let formatVersion: Int
    /// The sidebar group's id, which also names the file.
    public let id: UUID
    /// The group's name. Names need not be unique.
    public var name: String
    /// How many workspaces the group held when it was saved.
    public var workspaceCount: Int
    /// When the group was saved.
    public var savedAt: Date
    /// Whether saving the group also closed the window that held it.
    public var closedItsWindow: Bool
    /// The group's layout and contents.
    public var snapshot: Snapshot

    /// Creates a saved group in ``currentFormatVersion``.
    ///
    /// - Parameters:
    ///   - id: The sidebar group's id.
    ///   - name: The group's name.
    ///   - workspaceCount: How many workspaces the group holds.
    ///   - savedAt: When the group was saved.
    ///   - closedItsWindow: Whether the window closed with the group.
    ///   - snapshot: The group's layout and contents.
    public init(
        id: UUID,
        name: String,
        workspaceCount: Int,
        savedAt: Date,
        closedItsWindow: Bool,
        snapshot: Snapshot
    ) {
        self.formatVersion = Self.currentFormatVersion
        self.id = id
        self.name = name
        self.workspaceCount = workspaceCount
        self.savedAt = savedAt
        self.closedItsWindow = closedItsWindow
        self.snapshot = snapshot
    }
}
