import CmuxWorkspaces
import Foundation
import Observation

/// Keeps the copies of saved groups up to date while the groups are open.
///
/// It gets every capture that the app makes of its session and passes the saved
/// groups in it to the ``queue``. Nothing here waits for the disk.
///
/// Only ``savedIds`` can be observed.
@MainActor
@Observable
final class SavedWorkspaceGroupSaver {
    /// How much newer than an earlier launch's session its copies can be. A quit
    /// writes the copies just after it captured the session, and waits 2 seconds at most.
    private static let quitWriteDelay: TimeInterval = 10
    /// How much newer than the app's own last session a copy can be, for example
    /// after Save Group and then a crash. The autosave runs every 8 seconds and
    /// skips an unchanged session for up to 60, and an announced power-off pauses
    /// it for 60. The rest is for the search for agents and pauses while the user types.
    private static let sessionSaveDelay: TimeInterval = 120

    let queue: SavedWorkspaceGroupWriteQueue
    @ObservationIgnored private let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    /// Changes with every automatic save, so it is not observed.
    @ObservationIgnored private(set) var presence: SavedWorkspaceGroupPresence {
        didSet {
            if savedIds != presence.savedIds { savedIds = presence.savedIds }
        }
    }
    /// The groups that have a copy. It changes only when a group gets its first
    /// copy or loses it, so the menus can observe it.
    private(set) var savedIds: Set<UUID>
    /// Groups that another action is opening, closing or deleting. Set by the
    /// controller. They get no automatic saves meanwhile. If their window closes,
    /// they are still saved, except those in ``groupsBeingClosed``. One that ends
    /// meanwhile gets its closing date in ``finishProgress(of:closedAndSaved:)``.
    @ObservationIgnored var groupsInProgress: Set<UUID> = []
    /// The groups in progress that Close and Save is closing. Set by the controller.
    @ObservationIgnored var groupsBeingClosed: Set<UUID> = []
    /// Called with the agents that stopped because a window closed, for each of
    /// its groups that was saved. Set by the controller.
    @ObservationIgnored var didStopAgents: @MainActor ([SavedWorkspaceGroupStoppedAgent], UUID) -> Void = { _, _ in }
    /// The closed windows whose groups are still being written.
    @ObservationIgnored var closingWindows: [UUID: SavedWorkspaceGroupClosingWindow] = [:]
    /// The saves of groups whose window is closing, until ``noteOpenGroups()``
    /// finds the window gone. They give the copies their closing date.
    @ObservationIgnored var windowCloseSaves: [
        UUID: (window: ObjectIdentifier, save: Task<SavedWorkspaceGroupWriteQueue.Outcome, Never>)
    ] = [:]
    /// The groups in progress that ended since their action began.
    @ObservationIgnored private var endedInProgress: Set<UUID> = []
    /// Whether saved workspaces are being put in place right now.
    @ObservationIgnored private var isPuttingWorkspacesInPlace = false
    // The host owns the controller, which owns this, so it must not be retained.
    @ObservationIgnored unowned let host: any SavedWorkspaceGroupHosting

    init(store: SavedWorkspaceGroupStore<SessionWindowSnapshot>, host: any SavedWorkspaceGroupHosting) {
        self.host = host
        self.store = store
        queue = SavedWorkspaceGroupWriteQueue(store: store)
        let savedIds = store.savedIds()
        self.savedIds = savedIds
        presence = SavedWorkspaceGroupPresence(savedIds: savedIds)
        queue.didWrite = { [weak self] in self?.presence.didWrite($0) }
        queue.didRemove = { [weak self] in self?.presence.didDelete($0) }
    }

    /// Whether the group in this window has a copy and does not ignore it.
    func isSaved(_ groupId: UUID, in manager: TabManager) -> Bool {
        savedIds.contains(groupId)
            && manager.workspaceGroups.contains { $0.id == groupId && !$0.ignoresSavedCopy }
    }

    /// Reads the open windows, and marks groups that ended as closed now. Those
    /// in ``groupsInProgress`` wait until their action is done.
    ///
    /// A workspace that came back without its tabs gets a new stable id first.
    /// Noted under its saved id, it would count as departed once it has the new
    /// one, and its saved contents would leave the copy.
    ///
    /// Does nothing inside ``whilePuttingWorkspacesInPlace(_:)``.
    func noteOpenGroups() {
        guard !isPuttingWorkspacesInPlace else { return }
        let managers = host.liveManagers()
        for workspace in managers.flatMap(\.tabs) where workspace.cameBackWithoutTabs {
            workspace.takeFreshStableId()
        }
        let groups = managers.flatMap(\.workspaceGroups)
        let open = Dictionary(
            groups.map { ($0.id, Set(members(of: $0.id, in: managers).map(\.stableId))) },
            uniquingKeysWith: { first, _ in first }
        )
        // A second window can have an earlier version of a group that follows its copy.
        let followingTheirCopy = Set(groups.filter { !$0.ignoresSavedCopy }.map(\.id))
        let ended = presence.update(
            open: open, ignoringTheirCopy: Set(open.keys).subtracting(followingTheirCopy)
        )
        endedInProgress.formUnion(ended.intersection(groupsInProgress))
        for id in ended.subtracting(groupsInProgress) {
            queue.markClosed(id, at: Date(), unlessWrittenBy: windowCloseSaves[id]?.save)
        }
        // If the group opens again, the next time it ends is another one.
        let openWindows = Set(managers.map(ObjectIdentifier.init))
        windowCloseSaves = windowCloseSaves.filter { !ended.contains($0.key) && openWindows.contains($0.value.window) }
    }

    /// Ends the action on these groups, and marks those that ended during it as closed now.
    ///
    /// A group that opened again meanwhile, or whose copy is gone, gets no date.
    ///
    /// - Parameter closedAndSaved: Whether the action was a Close and Save that
    ///   succeeded. The copy it wrote already has the date.
    func finishProgress(of groupIds: Set<UUID>, closedAndSaved: Bool) {
        // While they still count as in progress, so that a group that this ended gets no second date.
        noteOpenGroups()
        groupsInProgress.subtract(groupIds)
        let ended = endedInProgress.intersection(groupIds)
        endedInProgress.subtract(groupIds)
        guard !closedAndSaved else { return }
        for id in ended.intersection(presence.savedIds).subtracting(openIds) {
            queue.markClosed(id, at: Date())
        }
    }

    /// Runs `work`, which opens saved workspaces, without noting what is open meanwhile.
    ///
    /// A new window saves the session as it registers. A workspace that failed
    /// to open is still in its group then, under its saved id. Noting it would
    /// give it a new id, so nothing could tell that it failed, or record it as
    /// seen, so the next save would drop its saved contents.
    func whilePuttingWorkspacesInPlace<Value>(_ work: () throws -> Value) rethrows -> Value {
        isPuttingWorkspacesInPlace = true
        defer { isPuttingWorkspacesInPlace = false }
        return try work()
    }

    /// The workspaces that were seen in an open group and are not in it any
    /// more, in any window. Call ``noteOpenGroups()`` first if the group can
    /// have ended since the last call.
    func departedStableIds(from groupId: UUID) -> Set<UUID> {
        presence.departed(
            from: groupId, openNow: Set(members(of: groupId, in: host.liveManagers()).map(\.stableId))
        )
    }

    /// Notes that a group's copy was written without the ``queue``.
    func didWriteCopy(of groupId: UUID) { presence.didWrite(groupId) }

    /// Notes that a group's copy was deleted without the ``queue``.
    func didDeleteCopy(of groupId: UUID) { presence.didDelete(groupId) }

    /// Makes every open version of a group ignore the copy, except the one in `manager`.
    ///
    /// Call it when that version was saved because the user asked for it. An
    /// automatic save of another version would replace what was just saved.
    func ignoreCopy(of groupId: UUID, except manager: TabManager) {
        for other in host.liveManagers() where other !== manager {
            for index in other.workspaceGroups.indices where other.workspaceGroups[index].id == groupId {
                other.workspaceGroups[index].ignoresSavedCopy = true
            }
        }
    }

    /// Notes what is open, then saves the open groups that have a copy.
    ///
    /// - Parameters:
    ///   - session: What was just captured. Nothing may have changed since.
    ///   - source: What the capture was made for, or `nil` for one that must not write.
    ///   - hasFreshAgents: Whether running agents were searched for just before
    ///     the capture. Without that, an automatic save could drop agents from
    ///     the copy, so it writes nothing.
    func sessionWasCaptured(
        _ session: AppSessionSnapshot, source: SavedWorkspaceGroupCaptureSource?, hasFreshAgents: Bool
    ) {
        noteOpenGroups()
        guard let source, source == .quit || hasFreshAgents else { return }
        for capture in captures(from: session, source: source, hasFreshAgents: hasFreshAgents) {
            queue.save(capture, onlyIfSaved: true)
        }
    }

    /// Flags groups that are open, or whose copy was written since launch or is
    /// newer than the session, so that an older version of them does not replace
    /// a newer copy.
    ///
    /// A group whose host group is followed already comes back as an ordinary one.
    ///
    /// Call it right before the windows of the previous launch open.
    func preparingToRestorePreviousLaunch(_ session: AppSessionSnapshot) -> AppSessionSnapshot {
        noteOpenGroups()
        let ids = openIds.union(presence.writtenSinceLaunch).union(queue.pendingIds)
        var prepared = ignoringCopies(
            of: ids.union(idsOfCopies(newerThan: session, by: Self.quitWriteDelay)), in: session
        )
        prepared.windows = prepared.windows.map { $0.leavingOutSecondFollowers(of: followedGroups) }
        return prepared
    }

    /// Flags groups whose copy is newer than the session that the app starts with.
    ///
    /// The merge handles a copy that is a little newer than the last session. It
    /// can be much newer if saves of the session failed or were held back.
    ///
    /// - Parameter isLastSession: Whether it is the app's own last session. Pass
    ///   `false` for the backup or an archived launch.
    func preparingToStart(with session: AppSessionSnapshot, isLastSession: Bool) -> AppSessionSnapshot {
        let margin = isLastSession ? Self.sessionSaveDelay : Self.quitWriteDelay
        return ignoringCopies(of: idsOfCopies(newerThan: session, by: margin), in: session)
    }

    /// Flags every group that has a copy, and those that are open now.
    ///
    /// Call it before a session from a file or another install opens. Its groups
    /// can have the ids of groups here, and its date says nothing about the copies here.
    func preparingToImport(_ session: AppSessionSnapshot) -> AppSessionSnapshot {
        noteOpenGroups()
        return ignoringCopies(of: idsWithCopyOrOpen, in: session)
    }

    /// Flags every group that has a copy, because the entry in Recently Closed
    /// can be older than the copy. Also flags groups that are open: once such a
    /// group is saved, only the version that is open now follows the copy.
    ///
    /// A group whose host group is followed already comes back as an ordinary one.
    func preparingToReopenClosedWindow(_ window: SessionWindowSnapshot) -> SessionWindowSnapshot {
        noteOpenGroups()
        return window.ignoringSavedCopies(of: idsWithCopyOrOpen).leavingOutSecondFollowers(of: followedGroups)
    }

    private var idsWithCopyOrOpen: Set<UUID> {
        presence.savedIds.union(store.savedIds()).union(openIds).union(queue.pendingIds)
    }

    /// Reads the dates of the files, not their contents.
    private func idsOfCopies(newerThan session: AppSessionSnapshot, by margin: TimeInterval) -> Set<UUID> {
        store.savedIds(modifiedAfter: Date(timeIntervalSince1970: session.createdAt + margin))
    }

    private func ignoringCopies(of ids: Set<UUID>, in session: AppSessionSnapshot) -> AppSessionSnapshot {
        var prepared = session
        prepared.windows = session.windows.map { $0.ignoringSavedCopies(of: ids) }
        return prepared
    }

    /// What the open groups follow, in all windows.
    var followedGroups: [FollowedGroup] { host.liveManagers().flatMap(\.workspaceGroups).compactMap(\.follows) }

    /// The groups that are open in any window.
    var openIds: Set<UUID> { Set(host.liveManagers().flatMap(\.workspaceGroups).map(\.id)) }

    // MARK: Captures

    /// Takes the saved groups out of a session capture. A group that is not in
    /// it, for example because its window is past the limit, is left out.
    private func captures(
        from session: AppSessionSnapshot, source: SavedWorkspaceGroupCaptureSource, hasFreshAgents: Bool
    ) -> [SavedWorkspaceGroupCapture] {
        let managers = host.liveManagers()
        let capturedAt = Date()
        var takenIds: Set<UUID> = []
        return session.windows.flatMap { window -> [SavedWorkspaceGroupCapture] in
            // The session can also have a window that is only kept for recovery,
            // with an old state of a group that is open in another one.
            guard let windowId = window.windowId,
                  let owner = managers.first(where: { $0.windowId == windowId }) else { return [] }
            return (window.tabManager.workspaceGroups ?? []).compactMap { group in
                // If two windows have the group, the first one is saved.
                guard group.ignoresSavedCopy != true, isSaved(group.id, in: owner),
                      !groupsInProgress.contains(group.id), takenIds.insert(group.id).inserted else { return nil }
                return capture(
                    of: group, in: window, owner: owner,
                    closesWindow: source == .quit, hasScrollback: source == .quit,
                    hasFreshAgents: hasFreshAgents, replacesCopy: false, capturedAt: capturedAt
                )
            }
        }
    }

    /// Captures an open group with scrollback, for a save that the user asked for.
    ///
    /// Call ``noteOpenGroups()`` right before it.
    ///
    /// - Parameter resumeIndexes: The agents and resumable commands that are running now.
    func capture(
        of group: WorkspaceGroup, in manager: TabManager, resumeIndexes: ProcessDetectedResumeIndexes
    ) -> SavedWorkspaceGroupCapture {
        var window = host.windowShell(for: manager, keepingFrame: false)
        window.tabManager = manager.savedGroupSnapshot(
            of: group,
            members: members(of: group.id, in: [manager]).filter(\.canBeSavedWithGroup),
            keeping: [],
            resumeIndexes: resumeIndexes
        )
        var details = manager.savedGroupDetails(of: group, savedWith: window.tabManager.workspaces)
        // The details drop this with a header that cannot be saved, but the copy can still have that one.
        details.anchorWorkspaceProvenance = group.anchorWorkspaceProvenance.rawValue
        return capture(
            of: details, in: window, owner: manager,
            closesWindow: false, hasScrollback: true,
            hasFreshAgents: resumeIndexes.isFromFreshSearch, replacesCopy: group.ignoresSavedCopy, capturedAt: Date()
        )
    }

    /// Takes a group out of a window that was just captured.
    func capture(
        of group: SessionWorkspaceGroupSnapshot,
        in window: SessionWindowSnapshot,
        owner: TabManager,
        closesWindow: Bool,
        hasScrollback: Bool,
        hasFreshAgents: Bool,
        replacesCopy: Bool,
        capturedAt: Date
    ) -> SavedWorkspaceGroupCapture {
        let savableById = Dictionary(
            members(of: group.id, in: [owner]).filter(\.canBeSavedWithGroup).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var savedWorkspaces: [Workspace] = []
        let workspaces = window.tabManager.workspaces.filter { captured in
            // A blank workspace that got a new stable id after the capture does not match.
            guard captured.groupId == group.id, let workspace = captured.workspaceId.flatMap({ savableById[$0] }),
                  captured.stableId == workspace.stableId else { return false }
            savedWorkspaces.append(workspace)
            return true
        }
        let tabLimit = SessionPersistencePolicy.maxPanelsPerWorkspace
        var shell = window
        shell.tabManager = SessionTabManagerSnapshot(selectedWorkspaceIndex: nil, workspaces: [])
        shell.dock = nil
        let selectedIndex = window.tabManager.selectedWorkspaceIndex
        return SavedWorkspaceGroupCapture(
            group: group,
            headerStableId: owner.workspaceGroupAnchor(for: group.id)?.stableId,
            workspaces: workspaces,
            // From the windows, because the capture can lack a workspace that is open.
            departedStableIds: departedStableIds(from: group.id),
            shell: shell,
            selectedStableId: selectedIndex.flatMap { index in
                window.tabManager.workspaces.indices.contains(index)
                    ? window.tabManager.workspaces[index].stableId : nil
            },
            closesWindow: closesWindow,
            hasScrollback: hasScrollback,
            hasFreshAgents: hasFreshAgents,
            tabsNotRunning: Set(savedWorkspaces.flatMap(\.savedGroupTabsNotRunning)),
            replacesCopy: replacesCopy,
            exceedsTabLimit: savedWorkspaces.contains {
                $0.panels.count > tabLimit || ($0._dockSplit?.panels.count ?? 0) > tabLimit
            },
            capturedAt: capturedAt
        )
    }

    private func members(of groupId: UUID, in managers: [TabManager]) -> [Workspace] {
        managers.flatMap(\.tabs).filter { $0.groupId == groupId }
    }
}
