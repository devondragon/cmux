import CmuxWorkspaces
import Foundation
import Observation

/// Closes sidebar workspace groups into saved copies, opens them again, and manages the copies.
///
/// Every menu, shortcut, palette, socket and CLI entry goes through this type.
@MainActor
@Observable
final class SavedWorkspaceGroupController {
    @ObservationIgnored private let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    // The host owns the controller, so it outlives it and must not be retained.
    @ObservationIgnored private unowned let host: any SavedWorkspaceGroupHosting
    /// Groups being closed or opened. Both suspend, so a second request can arrive meanwhile.
    private var groupsInProgress: Set<UUID> = []

    init(store: SavedWorkspaceGroupStore<SessionWindowSnapshot>, host: any SavedWorkspaceGroupHosting) {
        self.store = store
        self.host = host
    }

    /// Describes what closing the group would interrupt or lose, or returns `nil` if there is no such group.
    func closeReview(groupId: UUID, in manager: TabManager) -> SavedWorkspaceGroupCloseReview? {
        manager.workspaceGrouping.deletionConfirmation(groupId: groupId).map {
            manager.savedGroupCloseReview(of: $0, agentIndex: SharedLiveAgentIndex.shared.index)
        }
    }

    /// Saves the group, then closes its workspaces, and its window if nothing else is in it.
    ///
    /// Nothing closes unless the saved copy is on disk and matches what is open.
    ///
    /// - Parameters:
    ///   - approval: What the caller accepted, usually the review it showed.
    ///   - callerPanelId: The terminal whose own command asked for this, if any.
    ///     That command does not count as work unless the terminal has a tracked agent.
    /// - Throws: ``SavedWorkspaceGroupError``. Nothing has closed then, and an
    ///   earlier saved copy is unchanged.
    func close(
        groupId: UUID,
        in manager: TabManager,
        approval: SavedWorkspaceGroupCloseApproval,
        callerPanelId: UUID? = nil
    ) async throws -> SavedWorkspaceGroupCloseResult {
        guard groupsInProgress.insert(groupId).inserted else {
            throw SavedWorkspaceGroupError.alreadyInProgress
        }
        defer { groupsInProgress.remove(groupId) }
        let host = host
        let result = try await SavedWorkspaceGroupCloseOperation(
            groupId: groupId, manager: manager, approval: approval, callerPanelId: callerPanelId,
            store: store, host: host
        ).run()
        // If this write fails, the next launch brings the group back and it
        // still has its saved copy, which opening handles.
        _ = await host.persistSession()
        return result
    }

    /// Opens saved groups, in the order given.
    ///
    /// A group that is already open stays in its window, and only its missing
    /// workspaces are added there. A saved copy is removed once the group and
    /// its workspaces are open and in the app session on disk; workspaces that
    /// did not open stay in the copy.
    ///
    /// If the group was ungrouped and all of its workspaces are still open, one
    /// of them is selected and the copy stays as it is.
    ///
    /// - Parameters:
    ///   - destination: Where groups that are not open yet go.
    ///   - activate: Whether to select what opened and bring its window forward.
    ///     When `false`, the selection in existing windows does not change.
    /// - Throws: ``SavedWorkspaceGroupError``. Nothing has opened then, and the
    ///   saved copies are unchanged.
    func open(
        ids: [UUID],
        destination: SavedWorkspaceGroupDestination,
        activate: Bool
    ) async throws -> SavedWorkspaceGroupOpenResult {
        var seen: Set<UUID> = []
        let groupIds = ids.filter { seen.insert($0).inserted }
        guard !groupIds.isEmpty else {
            return SavedWorkspaceGroupOpenResult(
                openedGroupIds: [], missingWorkspaceTitles: [], keptGroupIds: [], openOutsideGroupIds: []
            )
        }
        guard groupsInProgress.isDisjoint(with: groupIds) else {
            throw SavedWorkspaceGroupError.alreadyInProgress
        }
        groupsInProgress.formUnion(groupIds)
        defer { groupsInProgress.subtract(groupIds) }
        let host = host
        return try await SavedWorkspaceGroupOpenOperation(
            groupIds: groupIds,
            destination: destination,
            activate: activate,
            preparation: SavedWorkspaceGroupOpenPreparation(
                autoResumesAgents: AgentSessionAutoResumeSettings.isEnabled(), now: Date()
            ),
            store: store,
            host: host
        ).run()
    }

    /// Lists the saved groups, newest first.
    ///
    /// - Throws: ``SavedWorkspaceGroupError/storage(_:)`` when the folder cannot be read.
    func listings() async throws -> [SavedWorkspaceGroupListing] {
        try await SavedWorkspaceGroupError.wrappingStoreErrors { try await store.list() }
    }

    /// Deletes a saved group for good.
    ///
    /// - Throws: ``SavedWorkspaceGroupError``.
    func delete(id: UUID) async throws {
        guard groupsInProgress.insert(id).inserted else {
            throw SavedWorkspaceGroupError.alreadyInProgress
        }
        defer { groupsInProgress.remove(id) }
        try await SavedWorkspaceGroupError.wrappingStoreErrors { try await store.delete(id: id) }
    }
}
