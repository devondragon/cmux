import CmuxFoundation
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
    }

    /// Saves the group, then closes its workspaces, and its window if nothing else is in it.
    ///
    /// Nothing closes unless the saved copy is on disk and matches what is open.
    /// Workspaces of an earlier copy stay in it, unless they were open in the
    /// group and left it, or the group ignores that copy.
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
        // Closing suspends, so a second request can arrive meanwhile.
        try begin([groupId])
        defer { finish([groupId]) }
        // Automatic saves skip the group from here on. One that was on its way comes first.
        await saver.queue.wait(for: [groupId])
        let host = host
        let result = try await SavedWorkspaceGroupCloseOperation(
            groupId: groupId, manager: manager, approval: approval, callerPanelId: callerPanelId,
            store: store, host: host, saver: saver
        ).run()
        // A claim lasts a minute. Without this, reopening the group sooner
        // leaves a shell where the agent was.
        for agent in result.stoppedAgents {
            resumeLaunchGuard.releaseResumeLaunch(kind: agent.kind, sessionId: agent.sessionId)
        }
        stoppedProcesses[groupId] = result.stoppedAgents.reduce(into: []) { $0.formUnion($1.processes) }
        // If this write fails, the next launch brings the group back and it
        // still has its saved copy, which opening handles.
        _ = await host.persistSession(keepingScrollbackOf: [])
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
    /// - Parameters:
    ///   - destination: Where groups that are not open yet go.
    ///   - activate: Whether to select what opened and bring its window forward.
    ///     When `false`, the selection in existing windows does not change.
    /// - Throws: ``SavedWorkspaceGroupError``. Nothing has opened then.
    func open(
        ids: [UUID],
        destination: SavedWorkspaceGroupDestination,
        activate: Bool
    ) async throws -> SavedWorkspaceGroupOpenResult {
        var seen: Set<UUID> = []
        let groupIds = ids.filter { seen.insert($0).inserted }
        guard !groupIds.isEmpty else {
            return SavedWorkspaceGroupOpenResult(
                openedGroupIds: [], missingWorkspaceTitles: [], openOutsideGroupIds: []
            )
        }
        try begin(Set(groupIds))
        defer { finish(Set(groupIds)) }
        // The copy must have what an automatic save is still writing.
        await saver.queue.wait(for: Set(groupIds))
        let host = host
        // An agent can't resume here while its old process is still exiting.
        await processExit.wait(for: groupIds.reduce(into: []) { processes, id in
            processes.formUnion(stoppedProcesses.removeValue(forKey: id) ?? [])
        })
        return try await SavedWorkspaceGroupOpenOperation(
            groupIds: groupIds,
            destination: destination,
            activate: activate,
            preparation: SavedWorkspaceGroupOpenPreparation(
                autoResumesAgents: AgentSessionAutoResumeSettings.isEnabled(), now: Date()
            ),
            store: store,
            saver: saver,
            host: host
        ).run()
    }

    /// Lists the saved groups, newest first.
    ///
    /// - Throws: ``SavedWorkspaceGroupError/storage(_:)`` when the folder cannot be read.
    func listings() async throws -> [SavedWorkspaceGroupListing] {
        try await SavedWorkspaceGroupError.wrappingStoreErrors { try await store.list() }
    }

    /// Whether a group is saved under this id, even if its file cannot be read.
    func isSaved(id: UUID) async -> Bool {
        await store.contains(id: id)
    }

    /// Deletes a saved group for good.
    ///
    /// - Parameter revision: The version the user agreed to delete, or `nil` for whatever is saved.
    /// - Throws: ``SavedWorkspaceGroupError``.
    func delete(id: UUID, revision: SavedWorkspaceGroupRevision? = nil) async throws {
        try begin([id])
        defer { finish([id]) }
        if let error = await saver.queue.delete(id, revision: revision).value { throw error }
    }

    // MARK: Groups in progress

    /// Marks the groups as in progress, or throws if one of them already is.
    private func begin(_ groupIds: Set<UUID>) throws(SavedWorkspaceGroupError) {
        // First, so that a group that ended before this still gets its closing date.
        saver.noteOpenGroups()
        guard saver.groupsInProgress.isDisjoint(with: groupIds) else { throw .alreadyInProgress }
        saver.groupsInProgress.formUnion(groupIds)
    }

    private func finish(_ groupIds: Set<UUID>) {
        // While they still count as in progress, so that a group that this ended gets no second date.
        saver.noteOpenGroups()
        saver.groupsInProgress.subtract(groupIds)
    }
}
