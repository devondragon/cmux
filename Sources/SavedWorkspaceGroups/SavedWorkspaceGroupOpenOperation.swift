import CmuxWorkspaces
import Foundation

/// Opens saved groups. Their copies stay as they are.
@MainActor
struct SavedWorkspaceGroupOpenOperation {
    /// The groups to open, without duplicates.
    let groupIds: [UUID]
    let destination: SavedWorkspaceGroupDestination
    let activate: Bool
    /// Prepares every workspace of this open.
    let preparation: SavedWorkspaceGroupOpenPreparation
    let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    /// Knows which workspaces the user closed since their group opened.
    let saver: SavedWorkspaceGroupSaver
    let host: any SavedWorkspaceGroupHosting
    /// The paired Mac whose turn the caller already has.
    var hostInTurn: String?
    /// Waits for what must be done before the copies are read.
    var waitForEarlierWork: @MainActor () async -> Void = {}

    /// The copies as they were read, and their workspaces ready to open.
    private typealias Loaded = (copies: [SavedSidebarGroup], preparedWorkspaces: [[SessionWorkspaceSnapshot]])

    /// Opens the groups.
    ///
    /// - Throws: ``SavedWorkspaceGroupError``. Nothing has opened then.
    func run() async throws -> SavedWorkspaceGroupOpenResult {
        let loaded = try await load()
        let hostIDs = Set(loaded.copies.compactMap(\.snapshot.followedGroup?.hostID)).filter { $0 != hostInTurn }
        guard !hostIDs.isEmpty else { return try await open(loaded) }
        // Another group for the same host group may be on its way, and has nothing in a window yet.
        return try await host.inTurn(ofHosts: hostIDs) {
            // The copies can have changed during the wait.
            try await open(try await load())
        }
    }

    private func load() async throws -> Loaded {
        var copies: [SavedSidebarGroup] = []
        var preparedWorkspaces: [[SessionWorkspaceSnapshot]] = []
        var workNumbers: [Int?] = []
        // The window of an open group can close meanwhile. That writes its copy
        // again, and an earlier version must not open and then replace it.
        repeat {
            workNumbers = saver.queue.lastWorkNumbers(for: groupIds)
            await waitForEarlierWork()
            copies = []
            for id in groupIds {
                copies.append(try await SavedWorkspaceGroupError.wrappingStoreErrors { try await store.load(id: id) })
            }
            preparedWorkspaces = await prepareWorkspaces(of: copies)
        } while saver.queue.lastWorkNumbers(for: groupIds) != workNumbers
        return (copies, preparedWorkspaces)
    }

    private func open(_ loaded: Loaded) async throws -> SavedWorkspaceGroupOpenResult {
        let (copies, preparedWorkspaces) = loaded
        // Nothing suspends between reading what is open and opening the rest.
        // A group can have ended since this open began. What was closed in it then no longer counts.
        saver.noteOpenGroups()
        let earlierWorkspaceIds = Set(host.liveManagers().flatMap(\.tabs).map(\.id))
        let window = destinationWindow
        let plans = droppingSecondFollowers(from: droppingUsedKeys(
            from: makePlans(for: copies, preparedWorkspaces: preparedWorkspaces), window: window
        ))
        try checkWorkspaceLimit(plans, window: window)
        plans.forEach(rememberWorkspaces)
        let blankStableIds = saver.whilePuttingWorkspacesInPlace {
            // Restoring a viewer needs Claude's sessions again. Use the ones just found.
            Workspace.$preparedClaudeBackgroundSessions.withValue(preparation.backgroundSessions) {
                open(plans, window: window)
            }
        }
        // Before anything suspends, so a workspace that is closed right away is known to have opened.
        saver.noteOpenGroups()
        let opened = SavedWorkspaceGroupOpenContents(managers: host.liveManagers(), ignoring: blankStableIds)
        let missing = plans.map { plan in
            (plan.copy, opened.missingIndices(of: plan.copy).filter { !plan.skippedIndices.contains($0) })
        }
        for (copy, indices) in missing { noteFailures(at: indices, of: copy) }

        // Until the next save with scrollback, the text that just came back is only in
        // the copy. The session brings the group back after a crash, so it needs it too.
        let newWorkspaces = host.liveManagers().flatMap(\.tabs).filter { !earlierWorkspaceIds.contains($0.id) }
        await host.persistSession(keepingScrollbackOf: newWorkspaces)
        return SavedWorkspaceGroupOpenResult(
            openedGroupIds: copies.map(\.id).filter(opened.hasGroup),
            missingWorkspaceTitles: missing.flatMap { copy, indices in
                indices.map { index in
                    let workspace = copy.snapshot.tabManager.workspaces[index]
                    return workspace.customTitle ?? workspace.processTitle
                }
            },
            groupIdsWithMissingWorkspaces: Set(missing.filter { !$0.1.isEmpty }.map(\.0.id)),
            openOutsideGroupIds: copies.filter { copy in
                !opened.hasGroup(copy.id)
                    && !copy.snapshot.tabManager.workspaces.isEmpty
                    && opened.missingIndices(of: copy).isEmpty
            }.map(\.id)
        )
    }

    // MARK: Opening

    /// Prepares every workspace of every copy, in order. This looks through
    /// Claude's session files, so it stays off the main thread.
    private func prepareWorkspaces(of copies: [SavedSidebarGroup]) async -> [[SessionWorkspaceSnapshot]] {
        let preparation = preparation
        return await Task.detached(priority: .userInitiated) {
            copies.map { copy in
                copy.snapshot.tabManager.workspaces.map { workspace in
                    var prepared = preparation.prepare(workspace)
                    prepared.groupId = copy.id
                    return prepared
                }
            }
        }.value
    }

    /// - Returns: The stable ids of workspaces that failed in a new window.
    ///   They are closed again, but if that is refused they stay open and blank.
    private func open(_ plans: [SavedWorkspaceGroupOpenPlan], window: TabManager?) -> Set<UUID> {
        for plan in plans {
            guard let manager = plan.openIn, !plan.contents.workspaces.isEmpty else { continue }
            restore(plan, in: manager, selecting: nil)
        }
        let closedPlans = plans.filter { $0.openIn == nil && !$0.isOpenElsewhere }
        if closedPlans.isEmpty {
            if activate, let first = plans.first { show(first) }
        } else if let window {
            var selects = activate
            for plan in closedPlans {
                let index = selects ? plan.contents.savedGroupSelectionIndex : nil
                if restore(plan, in: window, selecting: index), index != nil { selects = false }
            }
            if activate { host.activate(window) }
        } else {
            return openInNewWindow(closedPlans)
        }
        return []
    }

    /// The chosen window, or `nil` for a new one.
    private var destinationWindow: TabManager? {
        guard case .window(let manager) = destination,
              host.liveManagers().contains(where: { $0 === manager }) else { return nil }
        return manager
    }

    /// Removes the key from each group that would share it with a group already
    /// in its window, or with an earlier one of this open. Creating a group with
    /// a key returns the first match, so a shared key could reach the wrong group.
    private func droppingUsedKeys(
        from plans: [SavedWorkspaceGroupOpenPlan], window: TabManager?
    ) -> [SavedWorkspaceGroupOpenPlan] {
        var usedKeys = Set(window?.workspaceGroups.compactMap(\.externalID) ?? [])
        return plans.map { plan in
            guard plan.openIn == nil, !plan.isOpenElsewhere,
                  let key = plan.contents.workspaceGroups?.first?.externalID,
                  !usedKeys.insert(key).inserted else { return plan }
            var plan = plan
            plan.contents.workspaceGroups?[0].externalID = nil
            return plan
        }
    }

    /// Makes ordinary groups of those whose host group is followed already, in any window or by an earlier one of
    /// this open. The follower keeps only one group in step with each group of a host.
    private func droppingSecondFollowers(from plans: [SavedWorkspaceGroupOpenPlan]) -> [SavedWorkspaceGroupOpenPlan] {
        var followed = saver.followedGroups
        return plans.map { plan in
            guard plan.openIn == nil, !plan.isOpenElsewhere,
                  let follows = plan.contents.workspaceGroups?.first?.follows else { return plan }
            guard followed.contains(where: follows.followsSameGroup) else {
                followed.append(follows)
                return plan
            }
            var plan = plan
            plan.contents.workspaceGroups?[0].follows = nil
            return plan
        }
    }

    /// Gives an open but empty group back what its copy's record says about the workspaces that come back.
    private func rememberWorkspaces(of plan: SavedWorkspaceGroupOpenPlan) {
        guard let manager = plan.openIn, let group = manager.workspaceGroups.first(where: { $0.id == plan.copy.id }),
              group.isEmpty, var follows = group.follows else { return }
        follows.remember(plan.contents.workspaces, from: plan.copy.snapshot.followedGroup)
        manager.setFollowedGroup(groupId: group.id, follows)
    }

    /// Lets the follower open the host's version of workspaces that failed. In the group's record they would
    /// otherwise look like ones that the user closed. Call it before anything suspends.
    private func noteFailures(at indices: [Int], of copy: SavedSidebarGroup) {
        guard !indices.isEmpty, let manager = window(showing: copy.id, in: host.liveManagers()),
              var follows = manager.workspaceGroups.first(where: { $0.id == copy.id })?.follows else { return }
        for index in indices {
            let records = copy.snapshot.tabManager.workspaces[index].surfaceProjections ?? []
            follows.opened.subtract(records.hostWorkspaces(on: follows.hostID))
        }
        manager.setFollowedGroup(groupId: copy.id, follows)
    }

    private func makePlans(
        for copies: [SavedSidebarGroup], preparedWorkspaces: [[SessionWorkspaceSnapshot]]
    ) -> [SavedWorkspaceGroupOpenPlan] {
        let managers = host.liveManagers()
        // A workspace that moved between groups can be in two saved copies.
        var takenStableIds = Set(managers.flatMap(\.tabs).map(\.stableId))
        return zip(copies, preparedWorkspaces).map { copy, workspaces in
            var saved = copy.snapshot.tabManager
            saved.workspaces = workspaces
            let openIn = window(showing: copy.id, in: managers)
            let skippedIndices = skippedIndices(in: saved.workspaces, of: copy.id, openIn: openIn)
            let indices = saved.workspaces.indices.filter { index in
                // Checked first, so another copy in this open can still bring the workspace back.
                guard !skippedIndices.contains(index) else { return false }
                return saved.workspaces[index].stableId.map { takenStableIds.insert($0).inserted } ?? true
            }
            var contents = saved.keepingSavedGroupWorkspaces(at: indices)
            if saved.workspaces.isEmpty {
                // The app session drops an empty group that is not pinned.
                contents.workspaceGroups = contents.workspaceGroups?.map { group in
                    var group = group
                    group.isPinned = true
                    return group
                }
            }
            return SavedWorkspaceGroupOpenPlan(
                copy: copy, contents: contents, openIn: openIn, skippedIndices: skippedIndices
            )
        }
    }

    /// The window that has the group. If two have it, the one whose version follows the copy.
    private func window(showing groupId: UUID, in managers: [TabManager]) -> TabManager? {
        managers.first { $0.workspaceGroups.contains { $0.id == groupId && !$0.ignoresSavedCopy } }
            ?? managers.first { $0.workspaceGroups.contains { $0.id == groupId } }
    }

    /// The workspaces of a copy that must not open into its open group.
    ///
    /// These are the ones that the user closed, or all of them if the group
    /// ignores its copy. An empty group gets back what the copy still has. A
    /// followed group can also show the host's version of one already.
    private func skippedIndices(
        in workspaces: [SessionWorkspaceSnapshot], of groupId: UUID, openIn manager: TabManager?
    ) -> Set<Int> {
        guard let group = manager?.workspaceGroups.first(where: { $0.id == groupId }) else { return [] }
        guard !group.ignoresSavedCopy else { return Set(workspaces.indices) }
        guard !group.isEmpty else { return [] }
        let departed = saver.departedStableIds(from: groupId)
        let shown = group.follows.map { follows in
            (manager?.tabs ?? []).filter { $0.groupId == groupId }
                .flatMap { $0.surfaceProjectionRecordsForSession ?? [] }.hostWorkspaces(on: follows.hostID)
        } ?? []
        return Set(workspaces.indices.filter { index in
            if workspaces[index].stableId.map(departed.contains) == true { return true }
            guard let hostID = group.follows?.hostID else { return false }
            return workspaces[index].hostWorkspaceIfOnlyAView(on: hostID).map(shown.contains) ?? false
        })
    }

    private func checkWorkspaceLimit(_ plans: [SavedWorkspaceGroupOpenPlan], window: TabManager?) throws {
        let limit = SessionPersistencePolicy.maxWorkspacesPerWindow
        let added = Dictionary(grouping: plans) { ($0.openIn ?? window).map(ObjectIdentifier.init) }
            .mapValues { plans in plans.reduce(0) { $0 + $1.contents.workspaces.count } }
        for (manager, count) in added where count > 0 {
            let existing = host.liveManagers().first { ObjectIdentifier($0) == manager }?.tabs.count ?? 0
            guard existing + count <= limit else {
                throw SavedWorkspaceGroupError.tooManyWorkspaces(limit: limit)
            }
        }
    }

    /// - Returns: Whether any workspace opened.
    @discardableResult
    private func restore(_ plan: SavedWorkspaceGroupOpenPlan, in manager: TabManager, selecting index: Int?) -> Bool {
        guard let group = plan.contents.workspaceGroups?.first else { return false }
        return !manager.restoreSavedGroup(
            group,
            workspaces: plan.contents.workspaces,
            selecting: index,
            excludingStableIdentities: host.liveManagers().reduce(into: []) { $0.formUnion($1.liveStableIdentitySet()) },
            excludingWorkspaceIds: host.liveManagers().reduce(into: []) { $0.formUnion($1.liveWorkspaceIdSet()) }
        ).isEmpty
    }

    /// - Returns: The stable ids of the workspaces that failed.
    private func openInNewWindow(_ plans: [SavedWorkspaceGroupOpenPlan]) -> Set<UUID> {
        guard let snapshot = SessionWindowSnapshot(joining: plans),
              let window = host.openWindow(snapshot, activate: activate) else { return [] }
        let manager = window.manager
        let savedByStableId = Dictionary(
            snapshot.tabManager.workspaces.compactMap { saved in saved.stableId.map { ($0, saved) } },
            uniquingKeysWith: { first, _ in first }
        )
        // Read the tabs before anything reorders them, because the ids are in tab order.
        let failed = zip(manager.tabs, window.panelIdsByWorkspace).compactMap { workspace, panelIds in
            savedByStableId[workspace.stableId]?.cameBack(withPanelIds: panelIds) == false ? workspace : nil
        }
        // A sorted group is sorted again, as in a window that groups are added to.
        manager.workspaces.sortKeptWorkspaceGroupsOnNextNormalization()
        guard !failed.isEmpty else {
            // Pinned groups go first, as in a window that groups are added to.
            manager.workspaces.normalizeWorkspaceGroupContiguity()
            return []
        }
        let failedStableIds = Set(failed.map(\.stableId))
        let failedSelection = failed.first { $0.id == manager.selectedTabId }
        let failedSelectionGroupId = failedSelection?.groupId
        // Out of their groups first: closing a group's last other member also
        // closes a generated anchor, which may be the one that opened.
        for workspace in failed {
            workspace.groupId = nil
        }
        // A pinned group outlives its last workspace, but only a group that was saved empty opens empty.
        let filledGroupIds = Set(plans.filter { !$0.contents.workspaces.isEmpty }.map(\.copy.id))
        let remainingGroupIds = Set(manager.tabs.compactMap(\.groupId))
        manager.workspaceGroups.removeAll {
            filledGroupIds.contains($0.id) && !remainingGroupIds.contains($0.id)
        }
        guard failed.count < manager.tabs.count else {
            _ = host.closeWindow(owning: manager)
            return failedStableIds
        }
        for workspace in failed {
            manager.closeWorkspace(workspace, recordHistory: false)
        }
        manager.workspaces.normalizeWorkspaceGroupContiguity()
        if failedSelection != nil {
            let group = manager.workspaceGroups.first { $0.id == failedSelectionGroupId }
                ?? manager.workspaceGroups.first { !$0.isEmpty }
            if let anchor = manager.tabs.first(where: { $0.id == group?.liveAnchorWorkspaceId }) {
                manager.selectWorkspace(anchor)
            }
        }
        return failedStableIds
    }

    /// Brings forward a group that had nothing to open: the group itself, or
    /// one of its workspaces if it was ungrouped.
    private func show(_ plan: SavedWorkspaceGroupOpenPlan) {
        let groupId = plan.copy.id
        let contents = plan.copy.snapshot.tabManager
        let selectedStableId = contents.savedGroupSelectionIndex.flatMap { contents.workspaces[$0].stableId }
        if let manager = plan.openIn {
            let anchorId = manager.workspaceGroups.first { $0.id == groupId }?.liveAnchorWorkspaceId
            let members = manager.tabs.filter { $0.groupId == groupId }
            if let workspace = members.first(where: { $0.stableId == selectedStableId })
                ?? members.first(where: { $0.id == anchorId }) {
                manager.selectWorkspace(workspace)
            }
            host.activate(manager)
            return
        }
        // The group is gone, but its workspaces are open on their own.
        let stableIds = [selectedStableId] + contents.workspaces.map(\.stableId)
        for case let stableId? in stableIds {
            for manager in host.liveManagers() {
                guard let workspace = manager.tabs.first(where: { $0.stableId == stableId }) else { continue }
                manager.selectWorkspace(workspace)
                host.activate(manager)
                return
            }
        }
    }
}
