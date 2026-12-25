public import Foundation

/// Why a ``SavedWorkspaceGroupStore`` operation failed.
public enum SavedWorkspaceGroupStoreError: Error, Equatable, Sendable {
    /// No file exists for the group.
    case notFound(UUID)
    /// The group's file is damaged. It is left as it is.
    case unreadable(UUID)
    /// The group's file exists but could not be read, for example because of its
    /// permissions. It is left as it is. Reading it again can work.
    case readFailed(UUID)
    /// The group's file was written in a newer format. It is left as it is.
    case newerFormat(UUID)
    /// The group was saved again since the caller listed it. The new file is left as it is.
    case changed(UUID)
    /// Writing or removing a file failed. Carries the system's description.
    case writeFailed(String)
    /// The folder exists but cannot be listed. Carries the system's description.
    case listFailed(String)
}
