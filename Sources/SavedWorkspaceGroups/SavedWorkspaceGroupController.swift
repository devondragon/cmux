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
    /// Open groups whose saved copy may hold the only scrollback on disk.
    @ObservationIgnored private var groupsNeedingCopy: Set<UUID> = []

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
        guard saver.groupsInProgress.insert(groupId).inserted else {
            throw SavedWorkspaceGroupError.alreadyInProgress
        }
        defer { saver.groupsInProgress.remove(groupId) }
        let host = host
        let result = try await SavedWorkspaceGroupCloseOperation(
            groupId: groupId, manager: manager, approval: approval, callerPanelId: callerPanelId,
            store: store, host: host
        ).run()
        // A claim lasts a minute. Without this, reopening the group sooner
        // leaves a shell where the agent was.
        for agent in result.stoppedAgents {
            resumeLaunchGuard.releaseResumeLaunch(kind: agent.kind, sessionId: agent.sessionId)
        }
        groupsNeedingCopy.remove(groupId)
        stoppedProcesses[groupId] = result.stoppedAgents.reduce(into: []) { $0.formUnion($1.processes) }
        // If this write fails, the next launch brings the group back and it
        // still has its saved copy, which opening handles.
        _ = await host.persistSession(keepingScrollbackOf: [])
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
        guard saver.groupsInProgress.isDisjoint(with: groupIds) else {
            throw SavedWorkspaceGroupError.alreadyInProgress
        }
        saver.groupsInProgress.formUnion(groupIds)
        defer { saver.groupsInProgress.subtract(groupIds) }
        let host = host
        // An agent can't resume here while its old process is still exiting.
        await processExit.wait(for: groupIds.reduce(into: []) { processes, id in
            processes.formUnion(stoppedProcesses.removeValue(forKey: id) ?? [])
        })
        let result = try await SavedWorkspaceGroupOpenOperation(
            groupIds: groupIds,
            destination: destination,
            activate: activate,
            preparation: SavedWorkspaceGroupOpenPreparation(
                autoResumesAgents: AgentSessionAutoResumeSettings.isEnabled(), now: Date()
            ),
            groupsNeedingCopy: groupsNeedingCopy,
            store: store,
            host: host
        ).run()
        groupsNeedingCopy.formUnion(result.groupsNeedingCopy)
        return result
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
        guard saver.groupsInProgress.insert(id).inserted else {
            throw SavedWorkspaceGroupError.alreadyInProgress
        }
        defer { saver.groupsInProgress.remove(id) }
        try await SavedWorkspaceGroupError.wrappingStoreErrors { try await store.delete(id: id, revision: revision) }
    }
}
