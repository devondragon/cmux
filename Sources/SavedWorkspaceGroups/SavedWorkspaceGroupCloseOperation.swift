import CmuxWorkspaces
import Foundation
import os

/// Saves one group and closes it, once the saved copy matches what is open.
@MainActor
struct SavedWorkspaceGroupCloseOperation {
    private static let logger = Logger(subsystem: "com.cmuxterm.app", category: "SavedWorkspaceGroups")

    let groupId: UUID
    let manager: TabManager
    let approval: SavedWorkspaceGroupCloseApproval
    /// The terminal whose own command asked for this close. Every check leaves that command out.
    let callerPanelId: UUID?
    let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    let host: any SavedWorkspaceGroupHosting
    /// Knows which workspaces left the group since it opened, and is told what this writes.
    let saver: SavedWorkspaceGroupSaver

    /// Saves and closes the group.
    ///
    /// The user can change the group while its file is being written. The copy
    /// is then rebuilt and written again, at most three times. Output that a
    /// terminal prints meanwhile does not count as a change. A workspace that
    /// joins the group after the first write starts is not saved. It stays open,
    /// outside the group.
    ///
    /// - Throws: ``SavedWorkspaceGroupError``. Nothing has closed then, and the
    ///   saved copy is as it was before.
    func run() async throws -> SavedWorkspaceGroupCloseResult {
        let earlierCopy = try await loadEarlierCopy()

        var hasSaved = false
        var closableIds: Set<UUID>?
        var windowMayClose = true
        var savesLeft = 3
        do {
            while savesLeft > 0 {
                // Also before the first save: the app's cached index can be older
                // than an agent that just resumed.
                let resumeIndexes = await host.loadResumeIndexes()
                let agentIndex = resumeIndexes.restorableAgentIndex
                // A workspace can have joined since the last round.
                saver.noteOpenGroups()
                // Nothing suspends between reading the state and building the copy.
                let state = try currentState(
                    resumeIndexes: resumeIndexes, closableIds: closableIds, windowMayClose: windowMayClose
                )
                // A later round can drop members, but never adds one.
                closableIds = Set(state.confirmation.memberWorkspaceIds)
                let (copy, capturedMembers) = try makeCopy(
                    of: state, addingTo: earlierCopy, resumeIndexes: resumeIndexes
                )
                // What the earlier copy added is not in the windows, so it must not count as a change.
                let savedContents = try capturedMembers.savedGroupContents()
                try await SavedWorkspaceGroupError.wrappingStoreErrors { try await store.save(copy) }
                saver.didWriteCopy(of: groupId)
                hasSaved = true
                savesLeft -= 1

                // Nothing suspends between this check and closing.
                guard try currentState(
                    resumeIndexes: resumeIndexes, closableIds: closableIds, windowMayClose: windowMayClose
                ) == state, try savedMembers(of: state).map({
                    $0.savedGroupComparisonSnapshot(resumeIndexes: resumeIndexes)
                }).savedGroupContents() == savedContents else { continue }
                // An agent that is only in the earlier copy did not stop now.
                func stoppedAgents(stillOpen: Set<UUID> = []) -> [SavedWorkspaceGroupStoppedAgent] {
                    let closed = capturedMembers.filter { workspace in
                        workspace.stableId.map { !stillOpen.contains($0) } ?? false
                    }
                    return SavedWorkspaceGroupStoppedAgent.agents(in: closed, agentIndex: agentIndex)
                }
                guard state.closesWindow else {
                    saver.ignoreCopy(of: groupId, except: manager)
                    let closedCount = manager.workspaceGrouping.deleteWorkspaceGroup(
                        confirmed: state.confirmation, recordHistory: false
                    )
                    return SavedWorkspaceGroupCloseResult(
                        groupId: groupId, closedWorkspaceCount: closedCount, closedWindow: false,
                        stoppedAgents: stoppedAgents(stillOpen: Set(manager.tabs.map(\.stableId)))
                    )
                }
                if host.closeWindow(owning: manager) {
                    saver.ignoreCopy(of: groupId, except: manager)
                    return SavedWorkspaceGroupCloseResult(
                        groupId: groupId, closedWorkspaceCount: state.windowWorkspaceIds.count, closedWindow: true,
                        stoppedAgents: stoppedAgents()
                    )
                }
                // The copy says the window closed, so write it once more
                // without the frame and close only the group.
                windowMayClose = false
                savesLeft += 1
            }
            throw SavedWorkspaceGroupError.changedWhileSaving
        } catch {
            if hasSaved { await putBack(earlierCopy) }
            throw error
        }
    }

    /// Reads what is open now, or throws if it cannot be closed with this approval.
    ///
    /// - Parameter closableIds: The members in the last copy, or `nil` before
    ///   the first one. Later joiners are left out of everything except the window's workspaces.
    private func currentState(
        resumeIndexes: ProcessDetectedResumeIndexes,
        closableIds: Set<UUID>?,
        windowMayClose: Bool
    ) throws -> SavedWorkspaceGroupCloseState {
        guard let group = manager.workspaceGroups.first(where: { $0.id == groupId }),
              let everyMember = manager.workspaceGrouping.deletionConfirmation(groupId: groupId) else {
            throw SavedWorkspaceGroupError.groupNotFound
        }
        let confirmation = closableIds.map { everyMember.keepingOnly($0) } ?? everyMember
        if closableIds?.isEmpty == false, confirmation.memberCount == 0, everyMember.memberCount > 0 {
            // Only later joiners are left in the group.
            throw SavedWorkspaceGroupError.changedWhileSaving
        }
        let review = manager.savedGroupCloseReview(
            of: confirmation,
            agentIndex: hasFreshAgents(resumeIndexes) ? resumeIndexes.restorableAgentIndex : nil,
            callerPanelId: callerPanelId
        )
        guard review.workspaceCount == 0 || review.unsavable.count < review.workspaceCount else {
            throw SavedWorkspaceGroupError.nothingToSave
        }
        guard approval.covers(review) else {
            throw SavedWorkspaceGroupError.needsConfirmation(review)
        }
        let members = manager.savedGroupMembers(of: confirmation)
        let unsavableIds = Set(review.unsavable.map(\.workspaceId))
        let savedMembers = members.filter { !unsavableIds.contains($0.id) }
        // A snapshot leaves out the tabs past its limit without an error.
        let tabLimit = SessionPersistencePolicy.maxPanelsPerWorkspace
        guard savedMembers.allSatisfy({
            $0.panels.count <= tabLimit && ($0._dockSplit?.panels.count ?? 0) <= tabLimit
        }) else {
            throw SavedWorkspaceGroupError.tooManyTabs(limit: tabLimit)
        }
        return SavedWorkspaceGroupCloseState(
            group: group,
            confirmation: confirmation,
            windowWorkspaceIds: manager.tabs.map(\.id),
            panelIdsByMember: Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0.savedGroupPanelIds) }),
            busyPanelIds: Set(review.busy.map(\.panelId)),
            unsavableWorkspaceIds: unsavableIds,
            closesWindow: windowMayClose
                && members.count == manager.tabs.count
                && manager.workspaceGroups.allSatisfy { $0.id == groupId }
                && host.canCloseWindow(owning: manager)
        )
    }

    private func savedMembers(of state: SavedWorkspaceGroupCloseState) -> [Workspace] {
        manager.savedGroupMembers(of: state.confirmation).filter { !state.unsavableWorkspaceIds.contains($0.id) }
    }

    /// Builds the copy to write. If the group follows its earlier copy, that one
    /// supplies the workspaces that stay in it, and what cannot be seen in the open ones.
    ///
    /// - Returns: The copy, and the members as they were captured, with nothing
    ///   added from the earlier copy.
    private func makeCopy(
        of state: SavedWorkspaceGroupCloseState,
        addingTo earlierCopy: SavedSidebarGroup?,
        resumeIndexes: ProcessDetectedResumeIndexes
    ) throws -> (copy: SavedSidebarGroup, capturedMembers: [SessionWorkspaceSnapshot]) {
        let savedMembers = savedMembers(of: state)
        var keptWorkspaces: [SessionWorkspaceSnapshot] = []
        if let earlierCopy {
            if !state.group.ignoresSavedCopy {
                keptWorkspaces = earlierCopy.workspacesToKeep(
                    capturedStableIds: Set(savedMembers.map(\.stableId)),
                    departedStableIds: saver.departedStableIds(from: groupId)
                )
            } else if savedMembers.isEmpty, !earlierCopy.snapshot.tabManager.workspaces.isEmpty {
                // This version replaces the copy, but a save without workspaces never empties one.
                return (earlierCopy, [])
            }
        }
        let workspaceCount = savedMembers.count + keptWorkspaces.count
        let limit = SessionPersistencePolicy.maxWorkspacesPerWindow
        guard workspaceCount <= limit else {
            throw SavedWorkspaceGroupError.tooManyWorkspaces(limit: limit)
        }

        var snapshot = host.windowShell(for: manager, keepingFrame: state.closesWindow)
        snapshot.dock = nil
        snapshot.tabManager = manager.savedGroupSnapshot(
            of: state.group, members: savedMembers, keeping: keptWorkspaces, resumeIndexes: resumeIndexes
        )
        // The members come first.
        let capturedMembers = Array(snapshot.tabManager.workspaces.prefix(savedMembers.count))
        if let earlierCopy, !state.group.ignoresSavedCopy {
            snapshot.tabManager.workspaces = earlierCopy.fillingGaps(
                in: capturedMembers,
                tabsNotRunning: Set(savedMembers.flatMap(\.savedGroupTabsNotRunning)),
                hasScrollback: true,
                hasFreshAgents: hasFreshAgents(resumeIndexes)
            ) + keptWorkspaces
        }
        if savedMembers.isEmpty, !keptWorkspaces.isEmpty,
           let earlierGroup = earlierCopy?.snapshot.tabManager.workspaceGroups?.first {
            // The open group is empty, so only the earlier copy knows the header.
            snapshot.tabManager.workspaceGroups?[0].takeHeader(of: earlierGroup, from: keptWorkspaces)
        }
        let copy = SavedSidebarGroup(
            id: groupId,
            name: state.group.name,
            workspaceCount: workspaceCount,
            savedAt: Date(),
            closedItsWindow: state.closesWindow,
            snapshot: snapshot
        )
        return (copy, capturedMembers)
    }

    /// Whether the search for agents finished in time. If not, the indexes hold
    /// what was known before, which can be about an earlier session.
    private func hasFreshAgents(_ resumeIndexes: ProcessDetectedResumeIndexes) -> Bool {
        resumeIndexes.surfaceResumeBindingIndex.isAvailable
    }

    /// Loads the group's earlier saved copy. One that cannot be read stops the
    /// close, because saving would have to overwrite it.
    private func loadEarlierCopy() async throws -> SavedSidebarGroup? {
        do {
            return try await store.load(id: groupId)
        } catch SavedWorkspaceGroupStoreError.notFound {
            return nil
        } catch let error as SavedWorkspaceGroupStoreError {
            throw SavedWorkspaceGroupError.storage(error)
        }
    }

    /// Undoes the saves of a close that did not finish.
    private func putBack(_ earlierCopy: SavedSidebarGroup?) async {
        do {
            if let earlierCopy {
                try await store.save(earlierCopy)
            } else {
                try await store.delete(id: groupId)
                saver.didDeleteCopy(of: groupId)
            }
        } catch SavedWorkspaceGroupStoreError.notFound {
            saver.didDeleteCopy(of: groupId)
        } catch {
            // The newer copy stays, which only repeats what is still open.
            Self.logger.error(
                "Saved group \(groupId.uuidString, privacy: .public) could not be put back: \(String(describing: error), privacy: .private)"
            )
        }
    }
}
