import CmuxSettings
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// What dmux remembers about the saved groups that are open.
@MainActor
@Suite(.serialized)
struct SavedWorkspaceGroupPresenceTests {
    private let groupId = UUID()
    private let a = UUID()
    private let b = UUID()

    // MARK: What was seen open

    @Test func departedIsWhatWasSeenAndLeft() {
        var presence = SavedWorkspaceGroupPresence(savedIds: [groupId])

        let ended = presence.update(open: [groupId: [a, b]], ignoringTheirCopy: [])

        #expect(ended.isEmpty)
        #expect(presence.departed(from: groupId, openNow: [a]) == [b])
        #expect(presence.departed(from: groupId, openNow: [a, b]).isEmpty)
        #expect(presence.departed(from: UUID(), openNow: []).isEmpty)
    }

    /// The copy can still have the workspace, for example if its write failed.
    @Test func departedWorkspaceIsRememberedWhileTheGroupIsOpen() {
        var presence = SavedWorkspaceGroupPresence(savedIds: [groupId])
        _ = presence.update(open: [groupId: [a, b]], ignoringTheirCopy: [])

        _ = presence.update(open: [groupId: [a]], ignoringTheirCopy: [])
        _ = presence.update(open: [groupId: []], ignoringTheirCopy: [])

        #expect(presence.departed(from: groupId, openNow: []) == [a, b])
    }

    @Test func endingAGroupForgetsIt() {
        var presence = SavedWorkspaceGroupPresence(savedIds: [groupId])
        _ = presence.update(open: [groupId: [a, b]], ignoringTheirCopy: [])

        #expect(presence.update(open: [:], ignoringTheirCopy: []) == [groupId])
        #expect(presence.update(open: [:], ignoringTheirCopy: []).isEmpty)

        _ = presence.update(open: [groupId: [a]], ignoringTheirCopy: [])
        #expect(presence.departed(from: groupId, openNow: [a]).isEmpty)
        #expect(presence.savedIds == [groupId])
    }

    /// The groups of every window are passed together, so the id is still there.
    @Test func movingToAnotherWindowIsNotAnEnd() {
        var presence = SavedWorkspaceGroupPresence(savedIds: [groupId])
        _ = presence.update(open: [groupId: [a], UUID(): [b]], ignoringTheirCopy: [])

        #expect(presence.update(open: [groupId: [a]], ignoringTheirCopy: []).isEmpty)
        #expect(presence.departed(from: groupId, openNow: []) == [a])
    }

    @Test func groupsWithoutACopyAreRecordedButNotReturned() {
        var presence = SavedWorkspaceGroupPresence(savedIds: [])
        _ = presence.update(open: [groupId: [a, b]], ignoringTheirCopy: [])
        #expect(presence.departed(from: groupId, openNow: [a]) == [b])
        #expect(presence.savedIds.isEmpty)

        #expect(presence.update(open: [:], ignoringTheirCopy: []).isEmpty)
        #expect(presence.departed(from: groupId, openNow: []).isEmpty)
    }

    @Test func workspaceClosedDuringTheFirstSaveLeavesTheCopy() {
        var presence = SavedWorkspaceGroupPresence(savedIds: [])
        _ = presence.update(open: [groupId: [a, b]], ignoringTheirCopy: [])

        // The save captured both. The second one closes before the write ends.
        presence.didWrite(groupId)
        _ = presence.update(open: [groupId: [a]], ignoringTheirCopy: [])

        #expect(presence.savedIds == [groupId])
        #expect(presence.writtenSinceLaunch == [groupId])
        #expect(presence.departed(from: groupId, openNow: [a]) == [b])
        #expect(presence.update(open: [:], ignoringTheirCopy: []) == [groupId])
    }

    @Test func workspaceClosedAfterDeletingAndSavingAgainLeavesTheCopy() {
        var presence = SavedWorkspaceGroupPresence(savedIds: [groupId])
        _ = presence.update(open: [groupId: [a, b]], ignoringTheirCopy: [])

        presence.didDelete(groupId)
        presence.didWrite(groupId)
        _ = presence.update(open: [groupId: [a]], ignoringTheirCopy: [])

        #expect(presence.departed(from: groupId, openNow: [a]) == [b])
    }

    /// The group is not saved any more, but it is still open.
    @Test func deletingTheCopyKeepsTheMembersSeen() {
        var presence = SavedWorkspaceGroupPresence(savedIds: [groupId])
        _ = presence.update(open: [groupId: [a, b]], ignoringTheirCopy: [])
        presence.didWrite(groupId)

        presence.didDelete(groupId)

        #expect(presence.savedIds.isEmpty)
        #expect(presence.writtenSinceLaunch.isEmpty)
        #expect(presence.departed(from: groupId, openNow: [a]) == [b])
        // It later ends without a copy.
        #expect(presence.update(open: [:], ignoringTheirCopy: []).isEmpty)
        #expect(presence.departed(from: groupId, openNow: []).isEmpty)
    }

    @Test func endedGroupThatIgnoredItsCopyIsNotReturned() {
        let other = UUID()
        var presence = SavedWorkspaceGroupPresence(savedIds: [groupId, other])
        _ = presence.update(open: [groupId: [a], other: [b]], ignoringTheirCopy: [groupId])

        #expect(presence.update(open: [:], ignoringTheirCopy: []) == [other])
        #expect(presence.departed(from: groupId, openNow: []).isEmpty)
    }

    @Test func changingTheFlagIsNotAnEnd() {
        var presence = SavedWorkspaceGroupPresence(savedIds: [groupId])
        _ = presence.update(open: [groupId: [a, b]], ignoringTheirCopy: [])

        #expect(presence.update(open: [groupId: [a]], ignoringTheirCopy: [groupId]).isEmpty)
        #expect(presence.departed(from: groupId, openNow: [a]) == [b])
        #expect(presence.update(open: [groupId: [a]], ignoringTheirCopy: []).isEmpty)
        #expect(presence.departed(from: groupId, openNow: [a]) == [b])
        #expect(presence.update(open: [:], ignoringTheirCopy: []) == [groupId])
    }

    // MARK: Groups that ignore their copy

    @Test(arguments: [false, true])
    func ignoringTheCopySurvivesTheSession(isEmpty: Bool) throws {
        let manager = makeWindow(workspaces: 3)
        let flagged = try makeGroup(in: manager, [manager.tabs[1]])
        let plain = try makeGroup(in: manager, [try #require(manager.tabs.last)])
        if isEmpty {
            manager.setWorkspaceGroupPinned(groupId: flagged, isPinned: true)
            manager.closeWorkspace(
                try #require(manager.tabs.first { $0.groupId == flagged }), recordHistory: false
            )
            #expect(manager.workspaceGroups.first { $0.id == flagged }?.isEmpty == true)
        }
        try ignoreCopy(of: flagged, in: manager)
        let snapshot = manager.sessionSnapshot(includeScrollback: false)
        let data = try JSONEncoder().encode(snapshot)

        let restored = makeWindow(workspaces: 1)
        restored.restoreSessionSnapshot(try JSONDecoder().decode(SessionTabManagerSnapshot.self, from: data))

        #expect(restored.workspaceGroups.first { $0.id == flagged }?.ignoresSavedCopy == true)
        #expect(restored.workspaceGroups.first { $0.id == plain }?.ignoresSavedCopy == false)
        let unflagged = try #require(snapshot.workspaceGroups?.first { $0.id == plain })
        let fields = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(unflagged)) as? [String: Any]
        )
        #expect(fields["name"] != nil)
        #expect(fields["ignoresSavedCopy"] == nil)
    }

    @Test func autosaveNoticesTheFlag() throws {
        let manager = makeWindow(workspaces: 2)
        let id = try makeGroup(in: manager, [manager.tabs[1]])
        let before = manager.sessionAutosaveFingerprint()

        try ignoreCopy(of: id, in: manager)

        #expect(manager.sessionAutosaveFingerprint() != before)
    }

    @Test func closeAndSaveDoesNotStoreTheFlag() throws {
        let manager = makeWindow(workspaces: 2)
        let id = try makeGroup(in: manager, [manager.tabs[1]])
        try ignoreCopy(of: id, in: manager)
        let group = try #require(manager.workspaceGroups.first { $0.id == id })

        let snapshot = manager.savedGroupSnapshot(
            of: group,
            members: manager.tabs.filter { $0.groupId == id },
            keeping: [],
            resumeIndexes: .cached(restorableAgentIndex: .empty)
        )

        let saved = try #require(snapshot.workspaceGroups?.first)
        #expect(saved.id == id)
        #expect(saved.ignoresSavedCopy == nil)
    }

    // MARK: Workspaces that came back blank

    @Test func blankWorkspaceIsMarked() throws {
        let manager = makeWindow(workspaces: 3)
        let (loose, member, broken) = (manager.tabs[0], manager.tabs[1], manager.tabs[2])
        _ = try makeGroup(in: manager, [member, broken])
        let brokenIds = [loose.stableId, broken.stableId]
        var snapshot = manager.sessionSnapshot(includeScrollback: false)
        for index in snapshot.workspaces.indices {
            guard let id = snapshot.workspaces[index].stableId, brokenIds.contains(id) else { continue }
            // Without its layout, no tab comes back.
            snapshot.workspaces[index].layout = .pane(SessionPaneLayoutSnapshot(panelIds: [], selectedPanelId: nil))
        }

        let restored = makeWindow(workspaces: 1)
        restored.restoreSessionSnapshot(snapshot)

        #expect(restored.tabs.count == 3)
        // Opening a group finds the workspaces that failed by their saved id.
        let blank = try #require(restored.tabs.first { $0.stableId == broken.stableId })
        #expect(restored.tabs.filter(\.cameBackWithoutTabs).map(\.stableId) == [broken.stableId])

        blank.takeFreshStableId()

        #expect(blank.stableId != broken.stableId)
        #expect(!blank.cameBackWithoutTabs)
        #expect(blank.sessionSnapshot(includeScrollback: false).stableId == blank.stableId)
    }

    // MARK: Fixtures

    private func makeWindow(workspaces count: Int) -> TabManager {
        let suiteName = "cmux.saved-group-presence-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = TabManager(
            autoWelcomeIfNeeded: false,
            settings: UserDefaultsSettingsClient(defaults: defaults),
            workspaceCustomizationStore: WorkspaceCustomizationStore(defaults: defaults),
            closeTabWarningDefaults: defaults
        )
        while manager.tabs.count < count {
            manager.addWorkspaceIfActive(placementOverride: .end, autoWelcomeIfNeeded: false)
        }
        return manager
    }

    private func makeGroup(in manager: TabManager, _ members: [Workspace]) throws -> UUID {
        try #require(manager.createWorkspaceGroup(name: "Group", childWorkspaceIds: members.map(\.id)))
    }

    private func ignoreCopy(of id: UUID, in manager: TabManager) throws {
        let index = try #require(manager.workspaceGroups.firstIndex { $0.id == id })
        manager.workspaceGroups[index].ignoresSavedCopy = true
    }
}
