import CmuxWorkspaces
import Foundation

extension TabManager {
    /// Adds a saved group and its workspaces to this window, after everything already in it.
    ///
    /// If the window already has the group, the workspaces join it and the
    /// group keeps its current details. A workspace that comes back without any
    /// of its tabs is closed again and left out of the result.
    ///
    /// - Parameters:
    ///   - group: The saved group. Its `anchorMemberIndex` counts within `workspaces`.
    ///   - workspaces: The workspaces to add, in sidebar order.
    ///   - index: The workspace to select at the end, or `nil` to leave the
    ///     selection alone. The anchor is selected if that workspace did not open.
    ///   - excludingStableIdentities: Stable ids in use in any window.
    ///   - excludingWorkspaceIds: Workspace ids in use in any window.
    /// - Returns: The indices of `workspaces` that opened.
    @discardableResult
    func restoreSavedGroup(
        _ group: SessionWorkspaceGroupSnapshot,
        workspaces savedWorkspaces: [SessionWorkspaceSnapshot],
        selecting index: Int?,
        excludingStableIdentities: Set<UUID>,
        excludingWorkspaceIds: Set<UUID>
    ) -> [Int] {
        let promptBatch = SurfaceResumeRunPromptBatch.shared
        promptBatch.beginRestorePass()
        defer { promptBatch.endRestorePass() }

        let stableIdentities = excludingStableIdentities.union(liveStableIdentitySet())
        var reservedWorkspaceIds = excludingWorkspaceIds.union(liveWorkspaceIdSet())
        var restored: [Int: Workspace] = [:]
        withFocusHistoryRecordingSuppressed {
            for (index, snapshot) in savedWorkspaces.enumerated() {
                restored[index] = restoreSavedGroupWorkspace(
                    snapshot,
                    excludingStableIdentities: stableIdentities,
                    reservedWorkspaceIds: &reservedWorkspaceIds
                )
            }
            restoreSavedGroupDocks(
                of: savedWorkspaces, into: restored, excludingStableIdentities: stableIdentities
            )
        }
        let openedIndices = restored.keys.sorted()
        // A group whose workspaces all failed has nothing to show.
        guard !openedIndices.isEmpty || savedWorkspaces.isEmpty else { return [] }

        let anchorIndex = group.anchorMemberIndex.flatMap { restored[$0] == nil ? nil : $0 }
            ?? openedIndices.first { savedWorkspaces[$0].workspaceId == group.anchorWorkspaceId }
        let anchor = (anchorIndex ?? openedIndices.first).flatMap { restored[$0] }
        addSavedGroup(group, anchor: anchor, isSavedAnchor: anchorIndex != nil)
        for workspace in restored.values {
            workspace.groupId = group.id
        }
        self.workspaces.normalizeWorkspaceGroupContiguity()

        for workspace in restored.values {
            for case let terminal as TerminalPanel in workspace.panels.values {
                scheduleInitialWorkspaceGitMetadataRefreshIfPossible(
                    workspaceId: workspace.id, panelId: terminal.id
                )
            }
        }
        if let index, let selected = restored[index] ?? anchor {
            selectWorkspace(selected)
        }
        return openedIndices
    }

    /// Adds one workspace at the end of the window without selecting it, or
    /// returns `nil` if none of its tabs came back. It is not in its group yet.
    private func restoreSavedGroupWorkspace(
        _ snapshot: SessionWorkspaceSnapshot,
        excludingStableIdentities: Set<UUID>,
        reservedWorkspaceIds: inout Set<UUID>
    ) -> Workspace? {
        let workspaceId = WorkspaceSessionRestoreIdentity().restoredWorkspaceId(
            persistedWorkspaceId: snapshot.workspaceId,
            stableId: snapshot.stableId,
            reservedWorkspaceIds: &reservedWorkspaceIds,
            excludingStableIdentities: excludingStableIdentities
        )
        guard let workspace = addWorkspaceIfActive(
            id: workspaceId,
            title: snapshot.customTitle ?? snapshot.processTitle,
            workingDirectory: snapshot.currentDirectory,
            select: false,
            placementOverride: .end,
            autoWelcomeIfNeeded: false,
            autoRefreshMetadata: false,
            normalizeWorkspaceGroupsAfterInsert: false,
            applyCreationTitleAsCustomTitle: false
        ) else { return nil }
        // Browser tabs load when they are first shown, as in a restored window.
        let panelIds = workspace.restoreSessionSnapshot(
            snapshot, excludingStableIdentities: excludingStableIdentities, deferBrowserPanels: true
        )
        // Its name can still change here, and that would sort a group it is in.
        workspace.groupId = nil
        guard snapshot.cameBack(withPanelIds: panelIds), !workspace.panels.isEmpty else {
            closeWorkspace(workspace, recordHistory: false)
            return nil
        }
        reconcileWorkspaceCustomization(afterRestoring: snapshot, to: workspace)
        return workspace
    }

    /// Restores the workspaces' Docks once all of the workspaces exist, because
    /// a Dock tab can come from another workspace.
    private func restoreSavedGroupDocks(
        of savedWorkspaces: [SessionWorkspaceSnapshot],
        into restored: [Int: Workspace],
        excludingStableIdentities: Set<UUID>
    ) {
        let workspacesByOriginalId = Dictionary(
            restored.compactMap { index, workspace in
                savedWorkspaces[index].workspaceId.map { ($0, workspace) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        for (index, workspace) in restored {
            guard let dock = savedWorkspaces[index].dock else { continue }
            workspace.dockSplit?.restoreSessionSnapshot(
                dock,
                excludingStableIdentities: excludingStableIdentities,
                deferBrowserPanels: true,
                sourceWorkspaceResolver: { workspacesByOriginalId[$0] }
            )
        }
    }

    /// Adds the group after the existing ones, or gives an open but empty group its anchor back.
    private func addSavedGroup(
        _ group: SessionWorkspaceGroupSnapshot, anchor: Workspace?, isSavedAnchor: Bool
    ) {
        let savedProvenance = group.anchorWorkspaceProvenance.flatMap(WorkspaceGroupAnchorProvenance.init(rawValue:))
        let provenance = isSavedAnchor || anchor == nil ? savedProvenance ?? .unknown : .user
        if let index = workspaceGroups.firstIndex(where: { $0.id == group.id }) {
            guard workspaceGroups[index].isEmpty, let anchor else { return }
            workspaceGroups[index].anchor = .workspace(anchor.id)
            workspaceGroups[index].anchorWorkspaceProvenance = provenance
            return
        }
        workspaceGroups.append(WorkspaceGroup(
            id: group.id,
            name: group.name,
            isCollapsed: group.isCollapsed,
            isPinned: group.isPinned ?? false,
            anchor: anchor.map { .workspace($0.id) } ?? .empty(group.id),
            customColor: group.customColor,
            iconSymbol: group.iconSymbol,
            externalID: group.externalID,
            anchorWorkspaceProvenance: provenance,
            keepsSortedByName: group.keepsSortedByName ?? false,
            follows: group.follows
        ))
    }
}
