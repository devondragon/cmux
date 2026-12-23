import CmuxWorkspaces
import Foundation

/// A saved workspace group whose contents are a window holding only that group.
typealias SavedSidebarGroup = SavedWorkspaceGroup<SessionWindowSnapshot>

extension TabManager {
    /// Captures a group and its workspaces, with scrollback.
    ///
    /// - Parameters:
    ///   - group: The group to capture.
    ///   - members: The workspaces to capture, in sidebar order.
    ///   - keptWorkspaces: Workspaces from an earlier saved copy, added after `members`.
    ///   - resumeIndexes: The agents and resumable commands that are running now.
    func savedGroupSnapshot(
        of group: WorkspaceGroup,
        members: [Workspace],
        keeping keptWorkspaces: [SessionWorkspaceSnapshot],
        resumeIndexes: ProcessDetectedResumeIndexes
    ) -> SessionTabManagerSnapshot {
        flushPendingPanelTitleUpdatesForWorkspaceSnapshot()
        let workspaces = members.map {
            $0.sessionSnapshot(
                includeScrollback: true,
                restorableAgentIndex: resumeIndexes.restorableAgentIndex,
                surfaceResumeBindingIndex: resumeIndexes.surfaceResumeBindingIndex
            )
        } + keptWorkspaces
        let anchorIndex = members.firstIndex { $0.id == group.liveAnchorWorkspaceId }
        // Opening gives the group another anchor then, which is the user's own workspace.
        let losesAnchor = anchorIndex == nil && !workspaces.isEmpty
        return SessionTabManagerSnapshot(
            selectedWorkspaceIndex: members.firstIndex { $0.id == selectedTabId },
            workspaces: workspaces,
            workspaceGroups: [
                SessionWorkspaceGroupSnapshot(
                    id: group.id,
                    name: group.name,
                    isCollapsed: group.isCollapsed,
                    anchorWorkspaceId: losesAnchor ? nil : group.anchorWorkspaceId,
                    anchorMemberIndex: anchorIndex,
                    anchorIsEmpty: workspaces.isEmpty ? true : nil,
                    isPinned: group.isPinned,
                    customColor: group.customColor,
                    iconSymbol: group.iconSymbol,
                    externalID: group.externalID,
                    anchorWorkspaceProvenance: losesAnchor
                        ? WorkspaceGroupAnchorProvenance.user.rawValue
                        : group.anchorWorkspaceProvenance.rawValue
                ),
            ]
        )
    }

    /// Encodes what a saved copy of `members` must have, to tell whether an earlier copy still matches.
    ///
    /// Two calls give the same data unless a tab, a draft, a name, the layout
    /// or something else that the user controls changed in between. Anything a
    /// program or a web page keeps changing on its own is left out, because a
    /// busy group could otherwise never close.
    ///
    /// - Parameters:
    ///   - members: The workspaces to encode, in sidebar order.
    ///   - resumeIndexes: The indexes the copy was made with.
    /// - Throws: ``SavedWorkspaceGroupError/storage(_:)`` if the workspaces cannot be encoded.
    func savedGroupContents(
        of members: [Workspace], resumeIndexes: ProcessDetectedResumeIndexes
    ) throws -> Data {
        let workspaces = members.map {
            $0.sessionSnapshot(
                includeScrollback: false,
                restorableAgentIndex: resumeIndexes.restorableAgentIndex,
                surfaceResumeBindingIndex: resumeIndexes.surfaceResumeBindingIndex
            ).withoutAutomaticChanges
        }
        do {
            return try SessionSnapshotCodingStack().run {
                let encoder = JSONEncoder()
                // Dictionaries have no order of their own.
                encoder.outputFormatting = .sortedKeys
                return try encoder.encode(workspaces)
            }
        } catch {
            throw SavedWorkspaceGroupError.storage(.writeFailed(error.localizedDescription))
        }
    }
}

private extension SessionWorkspaceSnapshot {
    /// A copy without the values that change while nobody touches the workspace.
    var withoutAutomaticChanges: SessionWorkspaceSnapshot {
        var kept = self
        kept.processTitle = ""
        kept.statusEntries = []
        kept.logEntries = []
        kept.progress = nil
        kept.gitBranch = nil
        kept.notifications = nil
        kept.hasUnreadIndicator = nil
        kept.panels = panels.map(\.withoutAutomaticChanges)
        kept.dock?.panels = dock?.panels.map(\.withoutAutomaticChanges) ?? []
        // Encoded in no fixed order.
        kept.dock?.sourceWorkspaceIdsByPanelId = nil
        return kept
    }
}

private extension SessionPanelSnapshot {
    var withoutAutomaticChanges: SessionPanelSnapshot {
        var kept = self
        kept.title = nil
        kept.gitBranch = nil
        kept.listeningPorts = []
        kept.ttyName = nil
        kept.notifications = nil
        kept.hasUnreadIndicator = nil
        kept.restoredUnreadContributesToWorkspace = nil
        kept.terminal?.scrollback = nil
        kept.terminal?.fontSizeChangeTokens = nil
        kept.terminal?.resumeBinding?.updatedAt = 0
        kept.terminal?.managedAgentResumeBinding?.updatedAt = 0
        // WebKit's own record of the page, such as its scroll position. The
        // addresses and history are separate values.
        kept.browser?.interactionState = nil
        return kept
    }
}
