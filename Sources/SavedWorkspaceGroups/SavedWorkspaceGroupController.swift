import CmuxWorkspaces
import Foundation
import Observation

/// Closes sidebar workspace groups into saved copies, and manages those copies.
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
        closeReview(groupId: groupId, in: manager, agentIndex: SharedLiveAgentIndex.shared.index)
    }

    /// Saves the group, then closes its workspaces, and its window if nothing else is in it.
    ///
    /// Nothing closes unless the saved copy is on disk.
    ///
    /// - Parameter confirmed: Whether to go ahead when the review needs confirmation.
    /// - Throws: ``SavedWorkspaceGroupError``.
    func close(
        groupId: UUID,
        in manager: TabManager,
        confirmed: Bool
    ) async throws -> SavedWorkspaceGroupCloseResult {
        guard groupsInProgress.insert(groupId).inserted else {
            throw SavedWorkspaceGroupError.alreadyInProgress
        }
        defer { groupsInProgress.remove(groupId) }
        let host = host

        try checkReview(
            groupId: groupId, in: manager, agentIndex: SharedLiveAgentIndex.shared.index, confirmed: confirmed
        )
        let knownUnsavableIds = Set(
            try members(of: confirmation(groupId: groupId, in: manager), in: manager)
                .filter { !$0.canBeSavedWithGroup }
                .map(\.id)
        )

        let resumeIndexes = await host.loadResumeIndexes()
        let earlierCopy = try await loadEarlierCopy(id: groupId)

        // From here to the save nothing suspends, so the review, the snapshot
        // and the workspaces to close all describe the same moment.
        try checkReview(
            groupId: groupId, in: manager, agentIndex: resumeIndexes.restorableAgentIndex, confirmed: confirmed
        )
        let current = try confirmation(groupId: groupId, in: manager)
        guard let group = manager.workspaceGroups.first(where: { $0.id == groupId }) else {
            throw SavedWorkspaceGroupError.groupNotFound
        }
        let members = members(of: current, in: manager)
        let savedMembers = members.filter(\.canBeSavedWithGroup)
        // A workspace that stopped being savable during the wait was not in
        // the review, so it stays open.
        let closing = current.keepingOnly(Set(savedMembers.map(\.id)).union(knownUnsavableIds))

        let openStableIds = Set(members.map(\.stableId))
        let keptWorkspaces = (earlierCopy?.snapshot.tabManager.workspaces ?? []).filter { workspace in
            workspace.stableId.map { !openStableIds.contains($0) } ?? true
        }
        let workspaceCount = savedMembers.count + keptWorkspaces.count
        let limit = SessionPersistencePolicy.maxWorkspacesPerWindow
        guard workspaceCount <= limit else {
            throw SavedWorkspaceGroupError.tooManyWorkspaces(limit: limit)
        }

        let closesWindow = closesWholeWindow(closing, in: manager)
        var snapshot = host.windowShell(for: manager, keepingFrame: closesWindow)
        snapshot.dock = nil
        snapshot.tabManager = manager.savedGroupSnapshot(
            of: group, members: savedMembers, keeping: keptWorkspaces, resumeIndexes: resumeIndexes
        )
        let saved = SavedSidebarGroup(
            id: groupId,
            name: group.name,
            workspaceCount: workspaceCount,
            savedAt: Date(),
            closedItsWindow: closesWindow,
            snapshot: snapshot
        )
        try await withStorageErrors { try await store.save(saved) }

        // The window may have gained or lost workspaces during the save.
        let result = closeWorkspaces(closing, in: manager)
        // If this write fails, the next launch brings the group back and it
        // still has its saved copy, which opening handles.
        _ = await host.persistSession()
        return result
    }

    /// Lists the saved groups, newest first.
    ///
    /// - Throws: ``SavedWorkspaceGroupError/storage(_:)`` when the folder cannot be read.
    func listings() async throws -> [SavedWorkspaceGroupListing] {
        try await withStorageErrors { try await store.list() }
    }

    /// Deletes a saved group for good.
    ///
    /// - Throws: ``SavedWorkspaceGroupError``.
    func delete(id: UUID) async throws {
        guard groupsInProgress.insert(id).inserted else {
            throw SavedWorkspaceGroupError.alreadyInProgress
        }
        defer { groupsInProgress.remove(id) }
        try await withStorageErrors { try await store.delete(id: id) }
    }

    // MARK: Closing

    private func closeReview(
        groupId: UUID,
        in manager: TabManager,
        agentIndex: RestorableAgentSessionIndex?
    ) -> SavedWorkspaceGroupCloseReview? {
        guard let confirmation = manager.workspaceGrouping.deletionConfirmation(groupId: groupId) else { return nil }
        let members = members(of: confirmation, in: manager)
        return SavedWorkspaceGroupCloseReview(
            groupId: groupId,
            groupName: confirmation.groupName,
            workspaceCount: members.count,
            busy: members.flatMap { workspace in
                workspace.savedGroupBusyTabTitles(agentIndex: agentIndex).map {
                    SavedWorkspaceGroupCloseReview.Item(workspaceTitle: workspace.title, tabTitle: $0)
                }
            },
            unsavableWorkspaceTitles: members.filter { !$0.canBeSavedWithGroup }.map(\.title)
        )
    }

    private func checkReview(
        groupId: UUID,
        in manager: TabManager,
        agentIndex: RestorableAgentSessionIndex?,
        confirmed: Bool
    ) throws {
        guard let review = closeReview(groupId: groupId, in: manager, agentIndex: agentIndex) else {
            throw SavedWorkspaceGroupError.groupNotFound
        }
        guard review.workspaceCount == 0
            || review.unsavableWorkspaceTitles.count < review.workspaceCount else {
            throw SavedWorkspaceGroupError.nothingToSave
        }
        guard confirmed || !review.needsConfirmation else {
            throw SavedWorkspaceGroupError.needsConfirmation(review)
        }
    }

    private func confirmation(
        groupId: UUID,
        in manager: TabManager
    ) throws -> WorkspaceGroupDeletionConfirmation {
        guard let confirmation = manager.workspaceGrouping.deletionConfirmation(groupId: groupId) else {
            throw SavedWorkspaceGroupError.groupNotFound
        }
        return confirmation
    }

    /// The confirmation's workspaces in sidebar order. The confirmation itself lists the anchor first.
    private func members(
        of confirmation: WorkspaceGroupDeletionConfirmation,
        in manager: TabManager
    ) -> [Workspace] {
        let ids = Set(confirmation.memberWorkspaceIds)
        return manager.tabs.filter { ids.contains($0.id) }
    }

    private func closesWholeWindow(
        _ confirmation: WorkspaceGroupDeletionConfirmation,
        in manager: TabManager
    ) -> Bool {
        let ids = Set(confirmation.memberWorkspaceIds)
        return manager.tabs.allSatisfy { ids.contains($0.id) }
            && manager.workspaceGroups.allSatisfy { $0.id == confirmation.groupId }
            && host.canCloseWindow(owning: manager)
    }

    private func closeWorkspaces(
        _ confirmation: WorkspaceGroupDeletionConfirmation,
        in manager: TabManager
    ) -> SavedWorkspaceGroupCloseResult {
        let openCount = manager.tabs.count
        if closesWholeWindow(confirmation, in: manager), host.closeWindow(owning: manager) {
            return SavedWorkspaceGroupCloseResult(
                groupId: confirmation.groupId, closedWorkspaceCount: openCount, closedWindow: true
            )
        }
        let closedCount = manager.workspaceGrouping.deleteWorkspaceGroup(
            confirmed: confirmation, recordHistory: false
        )
        return SavedWorkspaceGroupCloseResult(
            groupId: confirmation.groupId, closedWorkspaceCount: closedCount, closedWindow: false
        )
    }

    // MARK: Storage

    /// Loads the group's earlier saved copy. One that cannot be read stops the
    /// close, because saving would have to overwrite it.
    private func loadEarlierCopy(id: UUID) async throws -> SavedSidebarGroup? {
        do {
            return try await store.load(id: id)
        } catch SavedWorkspaceGroupStoreError.notFound {
            return nil
        } catch let error as SavedWorkspaceGroupStoreError {
            throw SavedWorkspaceGroupError.storage(error)
        }
    }

    private func withStorageErrors<Value: Sendable>(
        _ operation: () async throws -> Value
    ) async throws -> Value {
        do {
            return try await operation()
        } catch let error as SavedWorkspaceGroupStoreError {
            throw SavedWorkspaceGroupError.storage(error)
        }
    }
}
