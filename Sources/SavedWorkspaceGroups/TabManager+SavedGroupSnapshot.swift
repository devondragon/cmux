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
        return SessionTabManagerSnapshot(
            selectedWorkspaceIndex: members.firstIndex { $0.id == selectedTabId },
            workspaces: workspaces,
            workspaceGroups: [savedGroupDetails(of: group, savedWith: workspaces)]
        )
    }

    /// Captures the group itself: its name, look, settings and header.
    ///
    /// - Parameter workspaces: The workspaces that are saved with the group.
    func savedGroupDetails(
        of group: WorkspaceGroup, savedWith workspaces: [SessionWorkspaceSnapshot]
    ) -> SessionWorkspaceGroupSnapshot {
        // An open header that cannot be saved can still be in the earlier copy.
        let anchor = tabs.first { $0.id == group.liveAnchorWorkspaceId }
        let anchorIndex = anchor.flatMap { anchor in workspaces.firstIndex { $0.stableId == anchor.stableId } }
        // Opening gives the group another anchor then, which is the user's own workspace.
        let losesAnchor = anchorIndex == nil && !workspaces.isEmpty
        return SessionWorkspaceGroupSnapshot(
            id: group.id,
            name: group.name,
            isCollapsed: group.isCollapsed,
            // A kept workspace can have another id than the open one.
            anchorWorkspaceId: losesAnchor
                ? nil : anchorIndex.flatMap { workspaces[$0].workspaceId } ?? group.anchorWorkspaceId,
            anchorMemberIndex: anchorIndex,
            anchorIsEmpty: workspaces.isEmpty ? true : nil,
            isPinned: group.isPinned,
            customColor: group.customColor,
            iconSymbol: group.iconSymbol,
            externalID: group.externalID,
            anchorWorkspaceProvenance: losesAnchor
                ? WorkspaceGroupAnchorProvenance.user.rawValue
                : group.anchorWorkspaceProvenance.rawValue,
            keepsSortedByName: group.keepsSortedByName ? true : nil,
            follows: group.follows
        )
    }
}

extension Workspace {
    /// Captures the workspace to compare it with the copy that was just saved.
    ///
    /// Making the copy already updated the resume commands from `resumeIndexes`.
    /// Doing it again would count one search for processes twice, and a tab
    /// loses its `ssh` command after a few searches that miss it.
    func savedGroupComparisonSnapshot(
        resumeIndexes: ProcessDetectedResumeIndexes
    ) -> SessionWorkspaceSnapshot {
        sessionSnapshot(
            includeScrollback: false,
            restorableAgentIndex: resumeIndexes.restorableAgentIndex,
            surfaceResumeBindingIndex: resumeIndexes.surfaceResumeBindingIndex,
            reconcilesResumeBindings: false
        )
    }
}

extension Collection where Element == SessionWorkspaceSnapshot {
    /// Encodes what a saved copy must have, to tell whether an earlier copy still matches.
    ///
    /// Two snapshots give the same data unless a tab, a draft, a name, the layout
    /// or something else that the user controls changed in between. Anything a
    /// program or a web page keeps changing on its own is left out, because a
    /// busy group could otherwise never close.
    ///
    /// - Throws: ``SavedWorkspaceGroupError/storage(_:)`` if the workspaces cannot be encoded.
    func savedGroupContents() throws(SavedWorkspaceGroupError) -> Data {
        try map(\.withoutAutomaticChanges).savedGroupComparisonData()
    }
}

extension SessionTabManagerSnapshot {
    /// Encodes what an open group and its saved copy must have in common: the
    /// workspaces, as in `savedGroupContents()` above, and the group's own details.
    ///
    /// The selected workspace is left out, because selecting one is not a change
    /// to the group.
    ///
    /// - Throws: ``SavedWorkspaceGroupError/storage(_:)`` if the snapshot cannot be encoded.
    func savedGroupContents() throws(SavedWorkspaceGroupError) -> Data {
        let details = (workspaceGroups ?? []).map { group in
            var details = group
            // A workspace can get a new id when it opens. The header's position stays.
            details.anchorWorkspaceId = nil
            // Whether the open group follows its copy is not part of the copy.
            details.ignoresSavedCopy = nil
            return details
        }
        return try workspaces.savedGroupContents() + details.savedGroupComparisonData()
    }
}

private extension Array where Element: Encodable {
    func savedGroupComparisonData() throws(SavedWorkspaceGroupError) -> Data {
        do {
            return try SessionSnapshotCodingStack().run {
                let encoder = JSONEncoder()
                // Dictionaries have no order of their own.
                encoder.outputFormatting = .sortedKeys
                return try encoder.encode(self)
            }
        } catch {
            throw .storage(.writeFailed(error.localizedDescription))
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
        // An agent's hooks report the same session again while it works.
        kept.terminal?.agent?.launchCommand?.capturedAt = nil
        kept.terminal?.resumeBinding?.updatedAt = 0
        kept.terminal?.resumeBinding?.launchCommand?.capturedAt = nil
        kept.terminal?.managedAgentResumeBinding?.updatedAt = 0
        kept.terminal?.managedAgentResumeBinding?.launchCommand?.capturedAt = nil
        // WebKit's own record of the page, such as its scroll position. The
        // addresses and history are separate values.
        kept.browser?.interactionState = nil
        return kept
    }
}
