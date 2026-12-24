import CmuxWorkspaces
import Foundation
import os

/// Opens saved groups, then removes from disk what is safely open.
@MainActor
struct SavedWorkspaceGroupOpenOperation {
    private static let logger = Logger(subsystem: "com.cmuxterm.app", category: "SavedWorkspaceGroups")

    /// The groups to open, without duplicates.
    let groupIds: [UUID]
    let destination: SavedWorkspaceGroupDestination
    let activate: Bool
    /// Prepares every workspace of this open.
    let preparation: SavedWorkspaceGroupOpenPreparation
    /// Groups whose saved copy must stay, from ``SavedWorkspaceGroupOpenResult/groupsNeedingCopy``.
    let groupsNeedingCopy: Set<UUID>
    let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    let host: any SavedWorkspaceGroupHosting

    /// Opens the groups.
    ///
    /// - Throws: ``SavedWorkspaceGroupError``. Nothing has opened then, and the
    ///   saved copies are unchanged.
    func run() async throws -> SavedWorkspaceGroupOpenResult {
        var copies: [SavedSidebarGroup] = []
        for id in groupIds {
            copies.append(try await SavedWorkspaceGroupError.wrappingStoreErrors { try await store.load(id: id) })
        }
        let preparedWorkspaces = await prepareWorkspaces(of: copies)

        // Nothing suspends between reading what is open and opening the rest.
        let earlierWorkspaceIds = Set(host.liveManagers().flatMap(\.tabs).map(\.id))
        // Restoring a viewer needs Claude's sessions again. Use the ones just found.
        let blankStableIds = try Workspace.$preparedClaudeBackgroundSessions.withValue(preparation.backgroundSessions) {
            try open(copies, preparedWorkspaces: preparedWorkspaces)
        }
        let opened = SavedWorkspaceGroupOpenContents(managers: host.liveManagers(), ignoring: blankStableIds)

        // The saved copies are the only place on disk that has the scrollback of what just opened.
        let newWorkspaces = host.liveManagers().flatMap(\.tabs).filter { !earlierWorkspaceIds.contains($0.id) }

        // One write covers every group. Removing a copy suspends, so each copy
        // is compared again with what is open at that moment.
        let session = await host.persistSession(keepingScrollbackOf: newWorkspaces)
        var keptGroupIds: [UUID] = []
        for copy in copies {
            var isComplete = true
            if let session, !groupsNeedingCopy.contains(copy.id) {
                isComplete = await !removeOpenWorkspaces(from: copy, writtenIn: session, ignoring: blankStableIds)
            }
            if isComplete, opened.missingIndices(of: copy).isEmpty { keptGroupIds.append(copy.id) }
        }
        return SavedWorkspaceGroupOpenResult(
            openedGroupIds: copies.map(\.id).filter(opened.hasGroup),
            missingWorkspaceTitles: copies.flatMap { copy in
                opened.missingIndices(of: copy).map { index in
                    let workspace = copy.snapshot.tabManager.workspaces[index]
                    return workspace.customTitle ?? workspace.processTitle
                }
            },
            keptGroupIds: keptGroupIds,
            openOutsideGroupIds: copies.filter { copy in
                !opened.hasGroup(copy.id)
                    && !copy.snapshot.tabManager.workspaces.isEmpty
                    && opened.missingIndices(of: copy).isEmpty
            }.map(\.id),
            groupsNeedingCopy: session == nil && !newWorkspaces.isEmpty ? Set(groupIds) : []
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
    private func open(
        _ copies: [SavedSidebarGroup], preparedWorkspaces: [[SessionWorkspaceSnapshot]]
    ) throws -> Set<UUID> {
        let window = destinationWindow
        let plans = droppingUsedKeys(
            from: makePlans(for: copies, preparedWorkspaces: preparedWorkspaces), window: window
        )
        try checkWorkspaceLimit(plans, window: window)

        for plan in plans {
            guard let manager = plan.openIn, !plan.contents.workspaces.isEmpty else { continue }
            restore(plan, in: manager, selecting: nil)
        }
        let closedPlans = plans.filter { $0.openIn == nil && !$0.isOpenElsewhere }
        if closedPlans.isEmpty {
            if activate, let first = copies.first { show(first) }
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

    private func makePlans(
        for copies: [SavedSidebarGroup], preparedWorkspaces: [[SessionWorkspaceSnapshot]]
    ) -> [SavedWorkspaceGroupOpenPlan] {
        let managers = host.liveManagers()
        // A workspace that moved between groups can be in two saved copies.
        var takenStableIds = Set(managers.flatMap(\.tabs).map(\.stableId))
        return zip(copies, preparedWorkspaces).map { copy, workspaces in
            var saved = copy.snapshot.tabManager
            saved.workspaces = workspaces
            let indices = saved.workspaces.indices.filter { index in
                saved.workspaces[index].stableId.map { takenStableIds.insert($0).inserted } ?? true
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
                copy: copy,
                contents: contents,
                openIn: managers.first { $0.workspaceGroups.contains { $0.id == copy.id } }
            )
        }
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
    private func show(_ copy: SavedSidebarGroup) {
        let contents = copy.snapshot.tabManager
        let managers = host.liveManagers()
        let selectedStableId = contents.savedGroupSelectionIndex.flatMap { contents.workspaces[$0].stableId }
        if let manager = managers.first(where: { $0.workspaceGroups.contains { $0.id == copy.id } }) {
            let anchorId = manager.workspaceGroups.first { $0.id == copy.id }?.liveAnchorWorkspaceId
            let members = manager.tabs.filter { $0.groupId == copy.id }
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
            for manager in managers {
                guard let workspace = manager.tabs.first(where: { $0.stableId == stableId }) else { continue }
                manager.selectWorkspace(workspace)
                host.activate(manager)
                return
            }
        }
    }

    // MARK: Removing the saved copy

    /// Deletes the copy, or cuts it down to the workspaces that are not both
    /// open now and in the session that was written.
    ///
    /// The copy stays as it is unless the group itself is in both, because
    /// nothing else has its name, color, icon and membership.
    ///
    /// - Returns: Whether the copy was deleted or cut down.
    private func removeOpenWorkspaces(
        from copy: SavedSidebarGroup, writtenIn session: AppSessionSnapshot, ignoring blankStableIds: Set<UUID>
    ) async -> Bool {
        let live = SavedWorkspaceGroupOpenContents(managers: host.liveManagers(), ignoring: blankStableIds)
        let written = SavedWorkspaceGroupOpenContents(session: session)
        let saved = copy.snapshot.tabManager
        let remaining = Set(live.missingIndices(of: copy)).union(written.missingIndices(of: copy)).sorted()
        guard live.hasGroup(copy.id), written.hasGroup(copy.id),
              remaining.isEmpty || remaining.count < saved.workspaces.count else { return false }
        do {
            if remaining.isEmpty {
                try await store.delete(id: copy.id)
            } else {
                var trimmed = copy
                trimmed.snapshot.tabManager = saved.keepingSavedGroupWorkspaces(at: remaining)
                trimmed.workspaceCount = remaining.count
                try await store.save(trimmed)
            }
            return true
        } catch SavedWorkspaceGroupStoreError.notFound {
            // Something else removed the file meanwhile.
            return true
        } catch {
            // The copy only repeats what is open, and opening it again adds nothing twice.
            Self.logger.error(
                "Saved group \(copy.id.uuidString, privacy: .public) could not be removed after opening: \(String(describing: error), privacy: .private)"
            )
            return false
        }
    }
}
