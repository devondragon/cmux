import Foundation

/// A window that closed while its saved groups are still being written.
///
/// It decides what goes to Recently Closed once the writes are done.
@MainActor
struct SavedWorkspaceGroupClosingWindow {
    /// The window as it was captured, with everything in it.
    let window: SessionWindowSnapshot
    /// The groups whose write is not done.
    private(set) var unfinishedGroupIds: Set<UUID>
    /// The ids of the workspaces that were saved, by group.
    private var savedWorkspaceIds: [UUID: Set<UUID>] = [:]
    private var hasFailed = false
    private let recordHistory: @MainActor (SessionWindowSnapshot?) -> Void

    init(
        window: SessionWindowSnapshot, groupIds: Set<UUID>,
        recordHistory: @escaping @MainActor (SessionWindowSnapshot?) -> Void
    ) {
        self.window = window
        unfinishedGroupIds = groupIds
        self.recordHistory = recordHistory
    }

    /// Notes that a group's write is done.
    ///
    /// - Parameter workspaceIds: The workspaces that are in the copy now, or
    ///   `nil` if it was not written.
    mutating func finishedWriting(_ groupId: UUID, savedWorkspaceIds workspaceIds: Set<UUID>?) {
        unfinishedGroupIds.remove(groupId)
        if let workspaceIds {
            savedWorkspaceIds[groupId] = workspaceIds
        } else {
            hasFailed = true
        }
    }

    /// Passes on what belongs in Recently Closed. That is the whole window if a
    /// group was not written. The groups that were written are then in both places.
    func record() {
        let isSaved = !hasFailed && unfinishedGroupIds.isEmpty
        recordHistory(window.leavingOutSavedGroups(isSaved ? savedWorkspaceIds : [:]))
    }
}
