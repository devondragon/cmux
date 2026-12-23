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

        // Nothing suspends between reading what is open and opening the rest.
        let result = try open(copies)

        // One write covers every group. Removing a copy suspends, so each copy
        // is compared again with what is open at that moment.
        guard let session = await host.persistSession() else { return result }
        for copy in copies {
            await removeOpenWorkspaces(from: copy, writtenIn: session)
        }
        return result
    }

    // MARK: Opening

    private func open(_ copies: [SavedSidebarGroup]) throws -> SavedWorkspaceGroupOpenResult {
        let plans = makePlans(for: copies)
        let window = destinationWindow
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
            openInNewWindow(closedPlans)
        }

        let live = SavedWorkspaceGroupOpenContents(managers: host.liveManagers())
        return SavedWorkspaceGroupOpenResult(
            openedGroupIds: copies.filter { live.containsAny(of: $0) }.map(\.id),
            missingWorkspaceTitles: copies.flatMap { copy in
                live.missingIndices(of: copy).map { index in
                    let workspace = copy.snapshot.tabManager.workspaces[index]
                    return workspace.customTitle ?? workspace.processTitle
                }
            }
        )
    }

    /// The chosen window, or `nil` for a new one.
    private var destinationWindow: TabManager? {
        guard case .window(let manager) = destination,
              host.liveManagers().contains(where: { $0 === manager }) else { return nil }
        return manager
    }

    private func makePlans(for copies: [SavedSidebarGroup]) -> [SavedWorkspaceGroupOpenPlan] {
        let managers = host.liveManagers()
        // A workspace that moved between groups can be in two saved copies.
        var takenStableIds = Set(managers.flatMap(\.tabs).map(\.stableId))
        return copies.map { copy in
            let saved = copy.snapshot.tabManager
            let indices = saved.workspaces.indices.filter { index in
                saved.workspaces[index].stableId.map { takenStableIds.insert($0).inserted } ?? true
            }
            var contents = saved.keepingSavedGroupWorkspaces(at: indices)
            contents.workspaces = contents.workspaces.map { workspace in
                var prepared = preparation.prepare(workspace)
                prepared.groupId = copy.id
                return prepared
            }
            if saved.workspaces.isEmpty {
                // The app session drops an empty group that is not pinned.
                contents.workspaceGroups?[0].isPinned = true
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

    private func openInNewWindow(_ plans: [SavedWorkspaceGroupOpenPlan]) {
        guard let snapshot = SessionWindowSnapshot(joining: plans),
              let window = host.openWindow(snapshot, activate: activate) else { return }
        let manager = window.manager
        let savedByStableId = Dictionary(
            snapshot.tabManager.workspaces.compactMap { saved in saved.stableId.map { ($0, saved) } },
            uniquingKeysWith: { first, _ in first }
        )
        // Read the tabs before anything reorders them, because the ids are in tab order.
        let failed = zip(manager.tabs, window.panelIdsByWorkspace).compactMap { workspace, panelIds in
            savedByStableId[workspace.stableId]?.cameBack(withPanelIds: panelIds) == false ? workspace : nil
        }
        guard failed.isEmpty || failed.count < manager.tabs.count else {
            _ = host.closeWindow(owning: manager)
            return
        }
        // Left open, an empty workspace would count as the saved one.
        let failedSelection = failed.first { $0.id == manager.selectedTabId }
        let failedSelectionGroupId = failedSelection?.groupId
        for workspace in failed {
            manager.closeWorkspace(workspace, recordHistory: false)
        }
        // A pinned group outlives its last workspace, but only a group that was saved empty opens empty.
        let filledGroupIds = Set(plans.filter { !$0.contents.workspaces.isEmpty }.map(\.copy.id))
        manager.workspaceGroups.removeAll { $0.isEmpty && filledGroupIds.contains($0.id) }
        manager.workspaces.normalizeWorkspaceGroupContiguity()
        if failedSelection != nil {
            let group = manager.workspaceGroups.first { $0.id == failedSelectionGroupId }
                ?? manager.workspaceGroups.first { !$0.isEmpty }
            if let anchor = manager.tabs.first(where: { $0.id == group?.liveAnchorWorkspaceId }) {
                manager.selectWorkspace(anchor)
            }
        }
    }

    /// Selects a group that was already open and brings its window forward.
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
    private func removeOpenWorkspaces(from copy: SavedSidebarGroup, writtenIn session: AppSessionSnapshot) async {
        let live = SavedWorkspaceGroupOpenContents(managers: host.liveManagers())
        let written = SavedWorkspaceGroupOpenContents(session: session)
        let saved = copy.snapshot.tabManager
        let remaining = Set(live.missingIndices(of: copy)).union(written.missingIndices(of: copy)).sorted()
        guard live.containsAny(of: copy), written.containsAny(of: copy),
              remaining.isEmpty || remaining.count < saved.workspaces.count else { return }
        do {
            if remaining.isEmpty {
                try await store.delete(id: copy.id)
            } else {
                var trimmed = copy
                trimmed.snapshot.tabManager = saved.keepingSavedGroupWorkspaces(at: remaining)
                trimmed.workspaceCount = remaining.count
                try await store.save(trimmed)
            }
        } catch {
            // The copy only repeats what is open, and opening it again adds nothing twice.
            Self.logger.error(
                "Saved group \(copy.id.uuidString, privacy: .public) could not be removed after opening: \(String(describing: error), privacy: .private)"
            )
        }
    }
}
