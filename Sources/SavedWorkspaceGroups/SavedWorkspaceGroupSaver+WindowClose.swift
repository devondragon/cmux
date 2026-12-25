import Foundation

extension SavedWorkspaceGroupSaver {
    /// Describes what closing the window means for its saved groups.
    ///
    /// - Parameter isLastWindow: Whether no other main window is open.
    func windowCloseReview(of manager: TabManager, isLastWindow: Bool) -> SavedWorkspaceGroupWindowClose {
        let groupIds = Set(manager.workspaceGroups.map(\.id).filter { isSaved($0, in: manager) })
        let members = isLastWindow ? [] : manager.tabs.filter { $0.groupId.map(groupIds.contains) == true }
        // The copies and Recently Closed both come from the capture.
        let capturedIds = Set(manager.sessionSnapshotWorkspaceIds())
        return SavedWorkspaceGroupWindowClose(
            unsavable: members.filter { capturedIds.contains($0.id) && !$0.canBeSavedWithGroup }
                .map { ($0.id, $0.title) },
            unrecoverable: members.filter { !capturedIds.contains($0.id) }.map { ($0.id, $0.title) },
            hasSavedGroups: !groupIds.isEmpty
        )
    }

    /// Whether any window has a group that follows its copy.
    var hasOpenSavedGroup: Bool {
        host.liveManagers().contains { manager in
            manager.workspaceGroups.contains { isSaved($0.id, in: manager) }
        }
    }

    /// Writes the window's saved groups and passes on what belongs in Recently Closed:
    /// the rest of the window, all of it if a write failed, or `nil` if nothing is left.
    ///
    /// Call it while the window still has its workspaces. A window without saved
    /// groups is passed on before this returns, any other one after the writes.
    ///
    /// These groups count as not saved and stay in the window that is passed on:
    /// - one that ignores its copy;
    /// - one that Close and Save is closing, because that close now fails and
    ///   puts the earlier copy back;
    /// - one that also follows its copy in another window. The next save there
    ///   would drop the workspaces of this window from the copy.
    ///
    /// - Parameters:
    ///   - window: The window as it was just captured, with scrollback.
    ///   - agentIndex: The agents that the capture was made with. They can be out
    ///     of date, so the copies keep agents that it does not have.
    func windowWillClose(
        _ window: SessionWindowSnapshot,
        manager: TabManager,
        agentIndex: RestorableAgentSessionIndex,
        recordHistory: @escaping @MainActor (SessionWindowSnapshot?) -> Void
    ) {
        noteOpenGroups()
        let otherManagers = host.liveManagers().filter { $0 !== manager }
        let capturedAt = Date()
        let captures = (window.tabManager.workspaceGroups ?? []).filter { group in
            isSaved(group.id, in: manager) && !groupsBeingClosed.contains(group.id)
                && !otherManagers.contains { isSaved(group.id, in: $0) }
        }.map { group in
            capture(
                of: group, in: window, owner: manager,
                closesWindow: true, hasScrollback: true, hasFreshAgents: false, replacesCopy: false,
                capturedAt: capturedAt
            )
        }
        let closing = SavedWorkspaceGroupClosingWindow(
            window: window, groupIds: Set(captures.map(\.group.id)), recordHistory: recordHistory
        )
        guard !captures.isEmpty else {
            closing.record()
            return
        }
        let closingId = UUID()
        closingWindows[closingId] = closing
        for capture in captures {
            // If the copy was deleted meanwhile, nothing is written, and history gets the group.
            let save = queue.save(capture, onlyIfSaved: true) { [weak self] outcome in
                self?.finishedWriting(capture, outcome: outcome, closingId: closingId, agentIndex: agentIndex)
            }
            windowCloseSaves[capture.group.id] = (ObjectIdentifier(manager), save)
        }
    }

    /// For a close that records no history: only marks the groups as closed.
    ///
    /// A group in ``groupsInProgress`` gets its date when that action is done.
    /// One that another window has too has not closed.
    func windowWillCloseWithoutHistory(manager: TabManager) {
        noteOpenGroups()
        let openElsewhere = Set(
            host.liveManagers().filter { $0 !== manager }.flatMap(\.workspaceGroups).map(\.id)
        )
        for group in manager.workspaceGroups where isSaved(group.id, in: manager)
            && !groupsInProgress.contains(group.id) && !openElsewhere.contains(group.id) {
            queue.markClosed(group.id, at: Date())
        }
    }

    /// Passes on every closed window whose groups are still being written, as a
    /// whole. Call it right before the app exits, because the writes may not finish.
    func recordUnfinishedWindowCloses() {
        let unfinished = closingWindows.values
        closingWindows = [:]
        unfinished.forEach { $0.record() }
    }

    private func finishedWriting(
        _ capture: SavedWorkspaceGroupCapture,
        outcome: SavedWorkspaceGroupWriteQueue.Outcome,
        closingId: UUID,
        agentIndex: RestorableAgentSessionIndex
    ) {
        let groupId = capture.group.id
        let copy = try? outcome.get()
        if let copy {
            // From the copy, because the capture can lack an agent that just
            // resumed, and that one still has its claim.
            let closedIds = Set(capture.workspaces.compactMap(\.stableId))
            let closed = copy.snapshot.tabManager.workspaces.filter { workspace in
                workspace.stableId.map(closedIds.contains) == true
            }
            didStopAgents(SavedWorkspaceGroupStoppedAgent.agents(in: closed, agentIndex: agentIndex), groupId)
        }
        // Not there any more if the app is about to exit and recorded it as a whole.
        guard var closing = closingWindows.removeValue(forKey: closingId) else { return }
        closing.finishedWriting(
            groupId, savedWorkspaceIds: copy == nil ? nil : Set(capture.workspaces.compactMap(\.workspaceId))
        )
        if closing.unfinishedGroupIds.isEmpty {
            closing.record()
        } else {
            closingWindows[closingId] = closing
        }
    }
}
