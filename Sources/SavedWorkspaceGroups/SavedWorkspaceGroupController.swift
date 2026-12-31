import CmuxFoundation
import CmuxWorkspaces
import Foundation
import Observation

/// Saves sidebar workspace groups, closes them into saved copies, opens them again, and manages the copies.
///
/// Every menu, shortcut, palette, socket and CLI entry goes through this type.
@MainActor
@Observable
final class SavedWorkspaceGroupController {
    @ObservationIgnored let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    // The host owns the controller, so it outlives it and must not be retained.
    @ObservationIgnored private unowned let host: any SavedWorkspaceGroupHosting
    /// Keeps the copies of open groups up to date.
    @ObservationIgnored let saver: SavedWorkspaceGroupSaver
    @ObservationIgnored private let resumeLaunchGuard: AgentResumeLaunchGuard
    @ObservationIgnored private let processExit: SavedWorkspaceGroupProcessExit
    /// The processes of agents that closing a group stopped, by group. They may still be exiting.
    @ObservationIgnored private var stoppedProcesses: [UUID: Set<AgentPIDProcessIdentity>] = [:]

    init(
        store: SavedWorkspaceGroupStore<SessionWindowSnapshot>,
        host: any SavedWorkspaceGroupHosting,
        resumeLaunchGuard: AgentResumeLaunchGuard = .shared,
        processExit: SavedWorkspaceGroupProcessExit = SavedWorkspaceGroupProcessExit()
    ) {
        self.store = store
        self.host = host
        saver = SavedWorkspaceGroupSaver(store: store, host: host)
        self.resumeLaunchGuard = resumeLaunchGuard
        self.processExit = processExit
        saver.didStopAgents = { [weak self] in self?.agentsStopped($0, in: $1) }
    }

    /// Saves an open group with scrollback. Nothing closes or stops, and automatic saves follow it from then on.
    ///
    /// A group that follows its copy is merged into it, as an automatic save does.
    /// One that ignores its copy replaces it, and follows it afterward. Other
    /// open versions of the group ignore the new copy.
    ///
    /// The next automatic save has what changes in the group during the write.
    ///
    /// - Throws: ``SavedWorkspaceGroupError``. An earlier saved copy is unchanged then.
    func save(groupId: UUID, in manager: TabManager) async throws -> SavedWorkspaceGroupSaveResult {
        try begin([groupId])
        defer { saver.finishProgress(of: [groupId], closedAndSaved: false) }
        // Automatic saves skip the group from here on. One that was on its way comes first.
        await saver.queue.wait(for: [groupId])
        let resumeIndexes = await host.loadResumeIndexes()
        // A workspace can have joined during the search. Nothing suspends between this and the capture.
        saver.noteOpenGroups()
        guard let group = manager.workspaceGroups.first(where: { $0.id == groupId }) else {
            throw SavedWorkspaceGroupError.groupNotFound
        }
        let members = manager.tabs.filter { $0.groupId == groupId }
        let unsavableTitles = members.filter { !$0.canBeSavedWithGroup }.map(\.title)
        guard members.isEmpty || unsavableTitles.count < members.count else {
            throw SavedWorkspaceGroupError.nothingToSave
        }
        let capture = saver.capture(of: group, in: manager, resumeIndexes: resumeIndexes)
        // It has scrollback, so nothing is written only if that would empty the copy.
        guard let written = try await saver.queue.save(capture).value.get() else {
            throw SavedWorkspaceGroupError.groupIsEmpty
        }
        if let index = manager.workspaceGroups.firstIndex(where: { $0.id == groupId }) {
            manager.workspaceGroups[index].ignoresSavedCopy = false
        }
        saver.ignoreCopy(of: groupId, except: manager)
        return SavedWorkspaceGroupSaveResult(
            groupId: groupId, savedWorkspaceCount: written.workspaceCount, unsavableTitles: unsavableTitles
        )
    }

    /// Saves the group, then closes its workspaces, and its window if nothing else is in it.
    ///
    /// Nothing closes unless the saved copy is on disk and matches what is open.
    /// Workspaces of an earlier copy stay in it, unless they were open in the
    /// group and left it, or the group ignores that copy.
    ///
    /// If the group follows one of another Mac, this waits for what is being
    /// opened from that Mac. In the middle of it, a workspace could be left
    /// beside the closed group, or be taken for one that the user closed.
    ///
    /// - Parameters:
    ///   - approval: What the caller accepted. Pass `.none` first: if closing would
    ///     stop or lose something, the error has the review to show.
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
        guard let hostID = manager.workspaceGroups.first(where: { $0.id == groupId })?.follows?.hostID else {
            return try await closeNow(
                groupId: groupId, in: manager, approval: approval, callerPanelId: callerPanelId
            )
        }
        return try await host.inTurn(ofHosts: [hostID]) { [self] in
            try await closeNow(groupId: groupId, in: manager, approval: approval, callerPanelId: callerPanelId)
        }
    }

    private func closeNow(
        groupId: UUID, in manager: TabManager, approval: SavedWorkspaceGroupCloseApproval, callerPanelId: UUID?
    ) async throws -> SavedWorkspaceGroupCloseResult {
        // Closing suspends, so a second request can arrive meanwhile.
        try begin([groupId])
        saver.groupsBeingClosed.insert(groupId)
        var isClosed = false
        defer {
            saver.groupsBeingClosed.remove(groupId)
            saver.finishProgress(of: [groupId], closedAndSaved: isClosed)
        }
        // Automatic saves skip the group from here on. One that was on its way comes first.
        await saver.queue.wait(for: [groupId])
        let host = host
        let result = try await SavedWorkspaceGroupCloseOperation(
            groupId: groupId, manager: manager, approval: approval, callerPanelId: callerPanelId,
            store: store, host: host, saver: saver
        ).run()
        isClosed = true
        agentsStopped(result.stoppedAgents, in: groupId)
        // If this write fails, the next launch brings the group back and it
        // still has its saved copy, which opening handles.
        await host.persistSession(keepingScrollbackOf: [])
        return result
    }

    /// Opens saved groups, in the order given.
    ///
    /// The saved copies stay as they are, and follow the open groups from then on.
    ///
    /// A group that is already open stays in its window. Workspaces that never
    /// opened are added there, but not those that the user closed since, unless
    /// the group is empty. A group that ignores its copy is only selected.
    ///
    /// If the group was ungrouped and all of its workspaces are still open, one
    /// of them is selected.
    ///
    /// Only one open group follows a group of another Mac. A copy that opens
    /// beside it is an ordinary group.
    ///
    /// - Parameters:
    ///   - destination: Where groups that are not open yet go.
    ///   - activate: Whether to select what opened and bring its window forward.
    ///     When `false`, the selection in existing windows does not change.
    ///   - hostInTurn: The paired Mac whose turn the caller already has, if any.
    /// - Throws: ``SavedWorkspaceGroupError``. Nothing has opened then.
    func open(
        ids: [UUID],
        destination: SavedWorkspaceGroupDestination,
        activate: Bool,
        hostInTurn: String? = nil
    ) async throws -> SavedWorkspaceGroupOpenResult {
        var seen: Set<UUID> = []
        let groupIds = ids.filter { seen.insert($0).inserted }
        guard !groupIds.isEmpty else {
            return SavedWorkspaceGroupOpenResult(
                openedGroupIds: [], missingWorkspaceTitles: [], groupIdsWithMissingWorkspaces: [],
                openOutsideGroupIds: []
            )
        }
        try begin(Set(groupIds))
        defer { saver.finishProgress(of: Set(groupIds), closedAndSaved: false) }
        let host = host
        return try await SavedWorkspaceGroupOpenOperation(
            groupIds: groupIds,
            destination: destination,
            activate: activate,
            preparation: SavedWorkspaceGroupOpenPreparation(
                autoResumesAgents: AgentSessionAutoResumeSettings.isEnabled(), now: Date()
            ),
            store: store,
            saver: saver,
            host: host,
            hostInTurn: hostInTurn,
            waitForEarlierWork: { [self] in
                // The copy must have what is still being written.
                await saver.queue.wait(for: Set(groupIds))
                // An agent can't resume here while its old process is still exiting.
                await processExit.wait(for: groupIds.reduce(into: []) { processes, id in
                    processes.formUnion(stoppedProcesses.removeValue(forKey: id) ?? [])
                })
            }
        ).run()
    }

    /// Lists the saved groups, newest first.
    ///
    /// - Throws: ``SavedWorkspaceGroupError/storage(_:)`` when the folder cannot be read.
    func listings() async throws -> [SavedWorkspaceGroupListing] {
        try await listingsWithOpenIds().listings
    }

    /// Lists the saved groups, newest first, with the groups that are open at that moment.
    ///
    /// It waits for what is still being written, and reads again if something
    /// was added meanwhile, such as the closing date of a group that ended.
    /// Otherwise a copy would soon have another date and revision than the
    /// ones listed. If the work never stops, the last reading counts.
    ///
    /// - Throws: ``SavedWorkspaceGroupError/storage(_:)`` when the folder cannot be read.
    func listingsWithOpenIds() async throws -> (listings: [SavedWorkspaceGroupListing], openIds: Set<UUID>) {
        let queue = saver.queue
        saver.noteOpenGroups()
        var readingsLeft = 5
        while true {
            await queue.wait(for: queue.pendingIds)
            let (isIdle, workCount) = (queue.pendingIds.isEmpty, queue.workCount)
            let listings = try await SavedWorkspaceGroupError.wrappingStoreErrors { try await store.list() }
            let openIds = openGroupIds()
            readingsLeft -= 1
            if (isIdle && queue.workCount == workCount) || readingsLeft == 0 { return (listings, openIds) }
        }
    }

    /// The groups that are open in any window, also those that ignore their copy or have none.
    func openGroupIds() -> Set<UUID> {
        saver.noteOpenGroups()
        return saver.openIds
    }

    /// Whether this open group has a saved copy and follows it.
    func isSaved(groupId: UUID, in manager: TabManager) -> Bool { saver.isSaved(groupId, in: manager) }

    /// Whether a group is saved under this id, even if its file cannot be read.
    func isSaved(id: UUID) async -> Bool {
        await store.contains(id: id)
    }

    /// Deletes a group's saved copy for good. If the group is open, it stays
    /// open and is not saved any more.
    ///
    /// - Parameter revision: The version the user agreed to delete, or `nil` for
    ///   whatever is saved. It does not count while the group is open and follows
    ///   its copy, because every automatic save makes another version then.
    /// - Throws: ``SavedWorkspaceGroupError``.
    func delete(id: UUID, revision: SavedWorkspaceGroupRevision? = nil) async throws {
        try begin([id])
        defer { saver.finishProgress(of: [id], closedAndSaved: false) }
        let followsCopy = host.liveManagers().contains { saver.isSaved(id, in: $0) }
        if let error = await saver.queue.delete(id, revision: followsCopy ? nil : revision).value { throw error }
    }

    /// Closes the group's workspaces into Recently Closed, then deletes its copy.
    ///
    /// A group that ignores its copy counts as not saved, so its copy stays.
    ///
    /// The group stays in progress until its copy is gone, so nothing can save
    /// it again meanwhile. If the copy cannot be deleted, it gets the closing date.
    ///
    /// - Parameter confirmation: What the user agreed to. Workspaces that joined
    ///   the group later stay open, outside the group.
    /// - Returns: How many workspaces closed, and why the copy could not be
    ///   deleted, or `nil` in place of the task if there was no copy to delete.
    /// - Throws: ``SavedWorkspaceGroupError/alreadyInProgress``. Nothing has closed then.
    func deleteGroup(
        confirmed confirmation: WorkspaceGroupDeletionConfirmation, in manager: TabManager
    ) throws(SavedWorkspaceGroupError) -> (
        closedCount: Int, copyDeletion: Task<SavedWorkspaceGroupError?, Never>?
    ) {
        let groupId = confirmation.groupId
        try begin([groupId])
        let deletesCopy = isSaved(groupId: groupId, in: manager)
        let closedCount = manager.workspaceGrouping.deleteWorkspaceGroup(confirmed: confirmation)
        guard deletesCopy else {
            saver.finishProgress(of: [groupId], closedAndSaved: false)
            return (closedCount, nil)
        }
        let deletion = saver.queue.delete(groupId, revision: nil)
        return (closedCount, Task {
            let error = await deletion.value
            saver.finishProgress(of: [groupId], closedAndSaved: false)
            // Something else deleted it, which is as good.
            if case .storage(.notFound) = error { return nil }
            return error
        })
    }

    /// Notes that closing a group stopped these agents, so that it can open again at once.
    func agentsStopped(_ agents: [SavedWorkspaceGroupStoppedAgent], in groupId: UUID) {
        // A claim lasts a minute. Without this, reopening the group sooner
        // leaves a shell where the agent was.
        for agent in agents {
            resumeLaunchGuard.releaseResumeLaunch(kind: agent.kind, sessionId: agent.sessionId)
        }
        stoppedProcesses[groupId] = agents.reduce(into: []) { $0.formUnion($1.processes) }
    }

    // MARK: Groups in progress

    /// Marks the groups as in progress, or throws if one of them already is.
    private func begin(_ groupIds: Set<UUID>) throws(SavedWorkspaceGroupError) {
        // First, so that a group that ended before this still gets its closing date.
        saver.noteOpenGroups()
        guard saver.groupsInProgress.isDisjoint(with: groupIds) else { throw .alreadyInProgress }
        saver.groupsInProgress.formUnion(groupIds)
    }
}
