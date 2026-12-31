import CmuxWorkspaces
import Foundation

extension SavedWorkspaceGroupCapture {
    /// Builds the copy to write over an earlier one.
    ///
    /// The captured workspaces come first, then the earlier ones that must stay.
    /// What the capture is missing, such as scrollback in an automatic save,
    /// comes from the earlier copy, unless `replacesCopy` is true.
    ///
    /// - Parameter earlier: The copy on disk, or `nil` if there is none.
    /// - Returns: The copy to write, or `nil` if the earlier one must stay as it
    ///   is. That is so when it already says the same, unless ``isAlwaysWritten``.
    ///   It is always so when `replacesCopy` is true, nothing was captured and the
    ///   earlier copy has workspaces, because a save without workspaces never
    ///   empties a copy.
    /// - Throws: ``SavedWorkspaceGroupError/tooManyTabs(limit:)`` or
    ///   ``SavedWorkspaceGroupError/tooManyWorkspaces(limit:)`` past a limit, and
    ///   ``SavedWorkspaceGroupError/storage(_:)`` if the copies cannot be compared.
    func merged(into earlier: SavedSidebarGroup?) throws(SavedWorkspaceGroupError) -> SavedSidebarGroup? {
        guard !exceedsTabLimit else {
            throw .tooManyTabs(limit: SessionPersistencePolicy.maxPanelsPerWorkspace)
        }
        if replacesCopy, workspaces.isEmpty, earlier?.snapshot.tabManager.workspaces.isEmpty == false {
            return nil
        }
        let earlier = replacesCopy ? nil : earlier
        let copy = try makeCopy(keepingFrom: earlier)
        guard let earlier, !isAlwaysWritten else { return copy }
        let isUnchanged = try copy.snapshot.tabManager.savedGroupContents()
            == earlier.snapshot.tabManager.savedGroupContents()
        return isUnchanged ? nil : copy
    }

    private func makeCopy(
        keepingFrom earlier: SavedSidebarGroup?
    ) throws(SavedWorkspaceGroupError) -> SavedSidebarGroup {
        let keptWorkspaces = (earlier?.workspacesToKeep(
            capturedStableIds: Set(workspaces.compactMap(\.stableId)),
            departedStableIds: departedStableIds
        ) ?? []).leavingOutViews(alreadyIn: { hostID in workspaces.map { $0.hostContents(on: hostID) } }, of: group.follows)
        let capturedWorkspaces = earlier?.fillingGaps(
            in: workspaces, tabsNotRunning: tabsNotRunning,
            hasScrollback: hasScrollback, hasFreshAgents: hasFreshAgents
        ) ?? workspaces
        let allWorkspaces = capturedWorkspaces + keptWorkspaces
        let limit = SessionPersistencePolicy.maxWorkspacesPerWindow
        guard allWorkspaces.count <= limit else { throw .tooManyWorkspaces(limit: limit) }

        var snapshot = shell
        snapshot.dock = nil
        if !closesWindow {
            snapshot.frame = nil
            snapshot.display = nil
            snapshot.configFrames = nil
        }
        snapshot.tabManager = SessionTabManagerSnapshot(
            selectedWorkspaceIndex: selectedStableId.flatMap { id in
                allWorkspaces.firstIndex { $0.stableId == id }
            },
            workspaces: allWorkspaces,
            workspaceGroups: [groupDetails(for: allWorkspaces, earlier: earlier)]
        )
        return SavedSidebarGroup(
            id: group.id,
            name: group.name,
            workspaceCount: allWorkspaces.count,
            savedAt: capturedAt,
            closedItsWindow: closesWindow,
            snapshot: snapshot
        )
    }

    /// The group's details, with its header found among the workspaces of the copy.
    ///
    /// An open group without workspaces has no header, so the earlier copy's
    /// header stays along with its workspaces.
    private func groupDetails(
        for allWorkspaces: [SessionWorkspaceSnapshot], earlier: SavedSidebarGroup?
    ) -> SessionWorkspaceGroupSnapshot {
        var details = group
        details.ignoresSavedCopy = nil
        guard !allWorkspaces.isEmpty else {
            details.anchorMemberIndex = nil
            details.anchorIsEmpty = true
            return details
        }
        if workspaces.isEmpty, let earlierGroup = earlier?.snapshot.tabManager.workspaceGroups?.first {
            details.takeHeader(of: earlierGroup, from: allWorkspaces)
            return details
        }
        // The open header can have another workspace id than its saved version. One
        // that came back without its tabs has a new stable id, but can have the same workspace id.
        let index = headerStableId.flatMap { id in allWorkspaces.firstIndex { $0.stableId == id } }
            ?? group.anchorWorkspaceId.flatMap { id in allWorkspaces.firstIndex { $0.workspaceId == id } }
        details.setHeader(at: index, of: allWorkspaces, provenance: group.anchorWorkspaceProvenance)
        return details
    }
}

extension SessionWorkspaceGroupSnapshot {
    /// Uses the header of another snapshot, if it is one of these workspaces, and what its record says about them.
    ///
    /// - Parameters:
    ///   - source: A group from the same copy as the workspaces, so its header has the same id there.
    ///   - workspaces: The workspaces that are saved with this group.
    mutating func takeHeader(of source: SessionWorkspaceGroupSnapshot, from workspaces: [SessionWorkspaceSnapshot]) {
        let index = source.anchorWorkspaceId.flatMap { id in workspaces.firstIndex { $0.workspaceId == id } }
        setHeader(at: index, of: workspaces, provenance: source.anchorWorkspaceProvenance)
        follows?.remember(workspaces, from: source.follows)
    }

    /// Makes one of the workspaces the header. Without one, opening picks
    /// another, which is the user's own workspace.
    fileprivate mutating func setHeader(
        at index: Int?, of workspaces: [SessionWorkspaceSnapshot], provenance: String?
    ) {
        anchorMemberIndex = index
        anchorIsEmpty = nil
        anchorWorkspaceId = index.flatMap { workspaces[$0].workspaceId }
        anchorWorkspaceProvenance = index == nil ? WorkspaceGroupAnchorProvenance.user.rawValue : provenance
    }
}

extension SavedSidebarGroup {
    /// The workspaces of this copy that a save must keep, in their saved order.
    ///
    /// A workspace leaves the copy only if it was seen open in the group and is
    /// not in it any more. One that is open but was not captured is in neither
    /// set, so it stays. A save without workspaces never empties the copy.
    ///
    /// - Parameters:
    ///   - capturedStableIds: The workspaces that the save already has.
    ///   - departedStableIds: The workspaces that left the group since launch.
    func workspacesToKeep(
        capturedStableIds: Set<UUID>, departedStableIds: Set<UUID>
    ) -> [SessionWorkspaceSnapshot] {
        let workspaces = snapshot.tabManager.workspaces
        let kept = workspaces.filter { workspace in
            guard let id = workspace.stableId else { return true }
            return !capturedStableIds.contains(id) && !departedStableIds.contains(id)
        }
        return capturedStableIds.isEmpty && kept.isEmpty ? workspaces : kept
    }

    /// Adds to captured workspaces what the capture could not see but this copy has.
    ///
    /// A terminal that moved to another workspace of the group, or into or out of
    /// a Dock, brings its scrollback along, but nothing else.
    ///
    /// - Parameters:
    ///   - captured: The workspaces as they were captured.
    ///   - tabsNotRunning: The tabs whose terminal is not running, where finding
    ///     no command says nothing.
    ///   - hasScrollback: Whether the capture includes what the terminals show.
    ///   - hasFreshAgents: Whether running agents were searched for just before the capture.
    func fillingGaps(
        in captured: [SessionWorkspaceSnapshot],
        tabsNotRunning: Set<SavedWorkspaceGroupTab>,
        hasScrollback: Bool,
        hasFreshAgents: Bool
    ) -> [SessionWorkspaceSnapshot] {
        let savedByStableId = Dictionary(
            snapshot.tabManager.workspaces.compactMap { workspace in
                workspace.stableId.map { ($0, workspace) }
            },
            uniquingKeysWith: { first, _ in first }
        )
        let savedAnywhere = terminalsByStableId
        return captured.map { workspace in
            let saved = workspace.stableId.flatMap { savedByStableId[$0] }
            // Pane and Dock tabs can share ids, and so can tabs of two workspaces.
            func keepsAgent(_ panelId: UUID, isInDock: Bool) -> Bool {
                guard let stableId = workspace.stableId else { return false }
                return !hasFreshAgents || tabsNotRunning.contains(
                    SavedWorkspaceGroupTab(workspaceStableId: stableId, isInDock: isInDock, panelId: panelId)
                )
            }
            var filled = workspace
            filled.panels = workspace.panels.fillingGaps(
                from: saved?.panels ?? [], or: savedAnywhere, hasScrollback: hasScrollback
            ) { keepsAgent($0, isInDock: false) }
            if let dock = workspace.dock {
                filled.dock?.panels = dock.panels.fillingGaps(
                    from: saved?.dock?.panels ?? [], or: savedAnywhere, hasScrollback: hasScrollback
                ) { keepsAgent($0, isInDock: true) }
            }
            return filled
        }
    }

    /// The terminals in all panes and Docks of this copy. If a stable id occurs
    /// more than once, the first terminal that has scrollback counts.
    private var terminalsByStableId: [UUID: SessionTerminalPanelSnapshot] {
        let panels = snapshot.tabManager.workspaces.flatMap { $0.panels + ($0.dock?.panels ?? []) }
        return Dictionary(
            panels.compactMap { panel in
                guard let id = panel.stableSurfaceId, let terminal = panel.terminal else { return nil }
                return (id, terminal)
            },
            uniquingKeysWith: { first, next in first.scrollback == nil ? next : first }
        )
    }
}

private extension [SessionPanelSnapshot] {
    /// Fills the terminals of one workspace, or of its Dock. A tab can get a new
    /// id when its group opens, but it keeps its stable id, also when it moves.
    ///
    /// - Parameters:
    ///   - savedPanels: The saved tabs of the same workspace or Dock.
    ///   - savedAnywhere: The saved terminals of the whole group by stable id. One
    ///     that is not in `savedPanels` gives only its scrollback.
    func fillingGaps(
        from savedPanels: [SessionPanelSnapshot],
        or savedAnywhere: [UUID: SessionTerminalPanelSnapshot],
        hasScrollback: Bool,
        keepsAgent: (UUID) -> Bool
    ) -> [SessionPanelSnapshot] {
        let savedByStableId = Dictionary(
            savedPanels.compactMap { panel in panel.stableSurfaceId.map { ($0, panel) } },
            uniquingKeysWith: { first, _ in first }
        )
        let savedById = Dictionary(savedPanels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return map { panel in
            guard var terminal = panel.terminal else { return panel }
            let savedHere = panel.stableSurfaceId.flatMap { savedByStableId[$0] }
            let savedElsewhere = savedHere == nil ? panel.stableSurfaceId.flatMap { savedAnywhere[$0] } : nil
            // A tab that moved here is not the one that had the same id here.
            let saved = savedElsewhere == nil ? (savedHere ?? savedById[panel.id])?.terminal : nil
            let savedScrollback = (savedElsewhere ?? saved)?.scrollback
            // Even a capture with scrollback can lack a terminal's text, for
            // example in a Dock terminal that is running a command.
            terminal.scrollback = hasScrollback
                ? terminal.scrollback ?? savedScrollback
                : savedScrollback ?? terminal.scrollback
            if let saved, keepsAgent(panel.id) { terminal.keepAgentIfMissing(from: saved) }
            var filled = panel
            filled.terminal = terminal
            return filled
        }
    }
}

private extension SessionTerminalPanelSnapshot {
    /// Takes the agent, or another command to resume, from the terminal's
    /// earlier copy if the capture found none.
    ///
    /// A managed binding names an agent session too, and so does a viewer that
    /// differs from the copy's. Taking the copy's agent beside one of them would
    /// give one terminal two sessions.
    mutating func keepAgentIfMissing(from saved: SessionTerminalPanelSnapshot) {
        let savedHasAgent = saved.agent != nil || saved.resumeBinding != nil
            || saved.managedAgentResumeBinding != nil || saved.claudeBackgroundViewer != nil
        guard agent == nil, resumeBinding == nil, managedAgentResumeBinding == nil, savedHasAgent,
              claudeBackgroundViewer == nil || claudeBackgroundViewer == saved.claudeBackgroundViewer
        else { return }
        agent = saved.agent
        hibernation = saved.hibernation
        resumeBinding = saved.resumeBinding
        managedAgentResumeBinding = saved.managedAgentResumeBinding
        claudeBackgroundViewer = saved.claudeBackgroundViewer
        wasAgentRunning = saved.wasAgentRunning
    }
}
