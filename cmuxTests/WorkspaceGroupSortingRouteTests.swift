import CmuxAgentJournal
import CmuxSettings
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// "Keep Sorted by Name" through the app's own routes. The order rules are
/// covered by `WorkspaceGroupSortingTests` in CmuxWorkspaces.
@MainActor
@Suite("Workspace group sorting routes", .serialized)
struct WorkspaceGroupSortingRouteTests {
    private let manager: TabManager
    private let groupId: UUID

    /// A window with "Above", a sorted group ("Header", "a", "c", "e") and "Below".
    init() throws {
        manager = Self.makeManager()
        try #require(manager.tabs.first).setCustomTitle("Above")
        var memberIds: [UUID] = []
        for title in ["Header", "e", "a", "c"] {
            memberIds.append(try Self.addWorkspace(title, to: manager).id)
        }
        _ = try Self.addWorkspace("Below", to: manager)
        groupId = try #require(manager.createWorkspaceGroup(name: "Group", childWorkspaceIds: memberIds))
        manager.workspaceGrouping.setWorkspaceGroupKeepsSortedByName(groupId: groupId, keepsSorted: true)
        #expect(memberTitles == ["Header", "a", "c", "e"])
        #expect(keepsSorted)
    }

    private static func makeManager() -> TabManager {
        let suiteName = "cmux.workspace-group-sorting-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return TabManager(
            autoWelcomeIfNeeded: false,
            settings: UserDefaultsSettingsClient(defaults: defaults),
            workspaceCustomizationStore: WorkspaceCustomizationStore(defaults: defaults),
            closeTabWarningDefaults: defaults
        )
    }

    @discardableResult
    private static func addWorkspace(_ title: String?, to manager: TabManager) throws -> Workspace {
        try #require(manager.addWorkspaceIfActive(
            title: title, placementOverride: .end, autoWelcomeIfNeeded: false
        ))
    }

    private var memberTitles: [String] { memberTitles(in: manager) }
    private var keepsSorted: Bool { keepsSorted(in: manager) }

    private func memberTitles(in manager: TabManager) -> [String] {
        manager.tabs.filter { $0.groupId == groupId }.map(\.title)
    }

    private func keepsSorted(in manager: TabManager) -> Bool {
        manager.workspaceGroups.first { $0.id == groupId }?.keepsSortedByName == true
    }

    private func workspace(_ title: String) throws -> Workspace {
        try #require(manager.tabs.first { $0.title == title })
    }

    // MARK: Joining

    @Test func newAndAddedWorkspacesTakeTheirPlaces() throws {
        _ = manager.createWorkspaceInGroup(groupId: groupId, placement: .top, title: "d")
        manager.addWorkspaceToGroup(workspaceId: try workspace("Below").id, groupId: groupId, placement: .end)
        #expect(memberTitles == ["Header", "a", "Below", "c", "d", "e"])
        #expect(keepsSorted)
    }

    @Test func aWorkspaceFromAnotherWindowTakesItsPlace() throws {
        let other = Self.makeManager()
        let moving = try Self.addWorkspace("b", to: other)
        let detached = try #require(other.detachWorkspace(tabId: moving.id))
        manager.attachWorkspace(detached, at: 0, select: false)
        manager.addWorkspaceToGroup(workspaceId: detached.id, groupId: groupId)
        #expect(memberTitles == ["Header", "a", "b", "c", "e"])
        #expect(keepsSorted)
    }

    @Test func aReopenedWorkspaceTakesItsPlace() throws {
        let closing = try workspace("c")
        let entry = ClosedWorkspaceHistoryEntry(
            workspaceId: closing.id,
            windowId: nil,
            workspaceIndex: 99,
            snapshot: closing.sessionSnapshot(includeScrollback: false)
        )
        manager.closeWorkspace(closing, recordHistory: false)
        #expect(memberTitles == ["Header", "a", "e"])

        #expect(manager.restoreClosedWorkspace(entry))

        #expect(memberTitles == ["Header", "a", "c", "e"])
        #expect(keepsSorted)
    }

    /// A reopened workspace first appears below the selected one and only then
    /// gets the name that was stored for it, so its group is not whole yet.
    @Test(arguments: [true, false])
    func reopeningUnderAnotherNameLeavesTheGroupWhereItIs(isSelectionNextToTheGroup: Bool) throws {
        #expect(manager.reorderWorkspace(tabId: try workspace("Below").id, toIndex: 0))
        #expect(manager.tabs.map(\.title) == ["Below", "Above", "Header", "a", "c", "e"])
        let entry = try closeWithAnotherStoredName("c", "z")
        manager.selectWorkspace(try workspace(isSelectionNextToTheGroup ? "Above" : "Below"))

        let events = try reorderEvents { #expect(manager.restoreClosedWorkspace(entry)) }

        #expect(manager.tabs.map(\.title) == ["Below", "Above", "Header", "a", "e", "z"])
        #expect(events.isEmpty)
        #expect(keepsSorted)
    }

    @Test func aSavedWorkspaceThatComesBackUnderAnotherNameTakesItsPlace() throws {
        let entry = try closeWithAnotherStoredName("c", "0")
        let group = try #require(
            manager.sessionSnapshot(includeScrollback: false).workspaceGroups?.first { $0.id == groupId }
        )

        let events = try reorderEvents {
            let opened = manager.restoreSavedGroup(
                group, workspaces: [entry.snapshot], selecting: nil,
                excludingStableIdentities: [], excludingWorkspaceIds: []
            )
            #expect(opened == [0])
        }

        #expect(manager.tabs.map(\.title) == ["Above", "Header", "0", "a", "e", "Below"])
        #expect(events.isEmpty)
        #expect(keepsSorted)
    }

    @Test(arguments: [true, false])
    func aWorkspaceThatAPhoneMovesInTakesItsPlace(namesAPlace: Bool) throws {
        var params = ["workspace_id": try workspace("Below").id.uuidString, "group_id": groupId.uuidString]
        if namesAPlace { params["before_workspace_id"] = try workspace("e").id.uuidString }
        try mobileMove(params)
        #expect(memberTitles == ["Header", "a", "Below", "c", "e"])
        #expect(keepsSorted)
    }

    @Test func aPhoneThatReordersMembersTurnsTheOptionOff() throws {
        try mobileMove([
            "workspace_id": try workspace("e").id.uuidString,
            "group_id": groupId.uuidString,
            "before_workspace_id": try workspace("c").id.uuidString,
        ])
        #expect(memberTitles == ["Header", "a", "e", "c"])
        #expect(!keepsSorted)
    }

    private func mobileMove(_ params: [String: Any]) throws {
        let previousManager = TerminalController.shared.activeTabManagerForCallerNotification()
        TerminalController.shared.setActiveTabManager(manager)
        defer { TerminalController.shared.setActiveTabManager(previousManager) }
        guard case .ok = TerminalController.shared.v2MobileWorkspaceMove(params: params) else {
            Issue.record("The move was refused")
            return
        }
    }

    // MARK: Names

    @Test func namesFromEveryWriterSortAgain() throws {
        manager.setCustomTitle(tabId: try workspace("a").id, title: "x")
        #expect(memberTitles == ["Header", "c", "e", "x"])
        try workspace("x").setCustomTitle("b")
        #expect(memberTitles == ["Header", "b", "c", "e"])

        let unnamed = try #require(manager.createWorkspaceInGroup(groupId: groupId))
        unnamed.applyProcessTitle("vim")
        #expect(manager.setCustomTitle(tabId: unnamed.id, title: "a1", source: .auto))
        #expect(memberTitles == ["Header", "a1", "b", "c", "e"])
        manager.clearCustomTitle(tabId: unnamed.id)
        #expect(memberTitles == ["Header", "b", "c", "e", "vim"])
        #expect(keepsSorted)
    }

    @Test func aLiveTitleDoesNotMoveItsWorkspace() throws {
        let unnamed = try #require(manager.createWorkspaceInGroup(groupId: groupId))
        let order = manager.tabs.map(\.id)
        for title in ["0 first", "zz last"] {
            unnamed.applyProcessTitle(title)
            #expect(unnamed.title == title)
            manager.workspaces.normalizeWorkspaceGroupContiguity()
            #expect(manager.tabs.map(\.id) == order)
        }
        #expect(keepsSorted)
    }

    /// The rename moves the workspace, so nothing after it may use its old position.
    @Test func aRenameThatMovesTheWorkspaceIsRecordedForThatWorkspace() throws {
        let renamed = try workspace("a")
        let neighbor = try workspace("c")
        manager.selectWorkspace(renamed)
        manager.setCustomTitle(tabId: neighbor.id, title: "c")
        #expect(manager.setCustomTitle(tabId: renamed.id, title: "z"))
        #expect(memberTitles == ["Header", "c", "e", "z"])
        #expect(manager.workspaceCustomizationStore.customization(for: renamed.stableId)?.customTitle == .value("z"))
        #expect(manager.workspaceCustomizationStore.customization(for: neighbor.stableId)?.customTitle == .value("c"))
        #expect(manager.selectedTabId == renamed.id)
    }

    @Test func aRenameSendsOneReorderEventAndOnlyWhenItMovesSomething() throws {
        let renamed = try workspace("a")
        let displaced = try workspace("c")
        #expect(reorderEvents { manager.setCustomTitle(tabId: renamed.id, title: "b") }.isEmpty)
        // The event's own workspace is the first one, so the renamed one leads.
        #expect(reorderEvents { manager.setCustomTitle(tabId: renamed.id, title: "d") } == [[renamed.id, displaced.id]])
    }

    /// The workspaces named as moved by each reorder event during `change`.
    private func reorderEvents(during change: () throws -> Void) rethrows -> [[UUID]] {
        var moved: [[UUID]] = []
        let observer = NotificationCenter.default.addObserver(
            forName: .workspaceOrderDidChange, object: manager, queue: nil
        ) { note in
            moved.append(note.userInfo?[WorkspaceOrderChangeNotificationKey.movedWorkspaceIds] as? [UUID] ?? [])
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try change()
        return moved
    }

    /// Closes a workspace whose stored name is newer than the one in its snapshot.
    private func closeWithAnotherStoredName(_ title: String, _ storedName: String) throws -> ClosedWorkspaceHistoryEntry {
        let closing = try workspace(title)
        let entry = ClosedWorkspaceHistoryEntry(
            workspaceId: closing.id,
            windowId: nil,
            workspaceIndex: try #require(manager.tabs.firstIndex { $0.id == closing.id }),
            snapshot: closing.sessionSnapshot(includeScrollback: false)
        )
        manager.closeWorkspace(closing, recordHistory: false)
        manager.workspaceCustomizationStore.setCustomTitle(storedName, for: closing.stableId)
        return entry
    }

    // MARK: A group with another workspace in between

    /// Moving a tab out of a member puts the new workspace below that member
    /// and outside the group.
    @Test func aTabMovedToANewWorkspaceDoesNotStopSorting() throws {
        manager.workspaceGrouping.setWorkspaceGroupKeepsSortedByName(groupId: groupId, keepsSorted: false)
        #expect(manager.reorderWorkspace(tabId: try workspace("e").id, before: try workspace("a").id))
        #expect(memberTitles == ["Header", "e", "a", "c"])
        let source = try workspace("e")
        manager.selectWorkspace(source)
        let pane = try #require(source.bonsplitController.allPaneIds.first)
        let moved = try #require(source.newTerminalSurface(inPane: pane, focus: false))
        source.setPanelCustomTitle(panelId: moved.id, title: "New")
        let app = AppDelegate.shared ?? AppDelegate()
        let windowId = UUID()
        app.registerMainWindowContextForTesting(windowId: windowId, tabManager: manager)
        defer { app.unregisterMainWindowContextForTesting(windowId: windowId) }
        _ = try #require(app.moveSurfaceToNewWorkspace(panelId: moved.id, focus: false, focusWindow: false))
        #expect(manager.tabs.map(\.title) == ["Above", "Header", "e", "New", "a", "c", "Below"])

        manager.workspaceGrouping.sortWorkspaceGroupByName(groupId: groupId)
        #expect(manager.tabs.map(\.title) == ["Above", "Header", "a", "New", "c", "e", "Below"])

        manager.workspaceGrouping.setWorkspaceGroupKeepsSortedByName(groupId: groupId, keepsSorted: true)
        manager.setCustomTitle(tabId: try workspace("a").id, title: "z")
        #expect(manager.tabs.map(\.title) == ["Above", "Header", "c", "New", "e", "z", "Below"])
        #expect(keepsSorted)
    }

    // MARK: Pins and the header

    @Test func pinsAndANewHeaderSortAgain() throws {
        manager.setPinned(try workspace("e"), pinned: true)
        #expect(memberTitles == ["Header", "e", "a", "c"])
        manager.setWorkspaceGroupAnchor(groupId: groupId, workspaceId: try workspace("c").id)
        #expect(memberTitles == ["c", "e", "a", "Header"])
        manager.closeWorkspace(try workspace("c"), recordHistory: false)
        #expect(memberTitles == ["e", "a", "Header"])
        #expect(keepsSorted)
    }

    // MARK: Notifications

    @Test func anActiveAgentRaisesTheGroupButNotItsWorkspace() throws {
        let manager = manager
        manager.selectWorkspace(try workspace("Below"))
        let controller = WorkspaceActivityReorderController(
            cooldown: 0,
            now: { Date(timeIntervalSinceReferenceDate: 10_000) },
            mode: { .agentActivity },
            isSidebarInteracting: { false },
            tabManagerForWorkspace: { _ in manager }
        )
        let member = try workspace("e")
        controller.agentActivity(.turnFinished, workspaceId: member.id)
        #expect(manager.tabs.map(\.title) == ["Header", "a", "c", "e", "Above", "Below"])
        controller.notificationRequestsReorder(workspaceId: try workspace("c").id)
        #expect(memberTitles == ["Header", "a", "c", "e"])
        #expect(controller.pendingWorkspaceIds.isEmpty)
        #expect(keepsSorted)
    }

    @Test func aNotificationRaisesTheGroupButNotItsWorkspace() throws {
        manager.moveTabToTopForNotification(try workspace("e").id)
        #expect(manager.tabs.map(\.title) == ["Header", "a", "c", "e", "Above", "Below"])
        #expect(keepsSorted)
    }

    @Test func aSubmittedPromptRaisesTheGroupButNotItsWorkspace() throws {
        let result = manager.handlePromptSubmit(
            workspaceId: try workspace("e").id, message: "Run the tests", iMessageModeEnabled: true
        )
        #expect(result?.reordered == true)
        #expect(manager.tabs.map(\.title) == ["Header", "a", "c", "e", "Above", "Below"])
        #expect(keepsSorted)
    }

    // MARK: Changing the order by hand

    @Test func movingAWorkspaceDownTurnsTheOptionOff() throws {
        #expect(manager.reorderWorkspace(tabId: try workspace("a").id, by: 1))
        #expect(memberTitles == ["Header", "c", "a", "e"])
        #expect(!keepsSorted)
    }

    // MARK: Persistence

    @Test func theOptionSurvivesARelaunchInTheOrderThatWasSaved() throws {
        let unnamed = try #require(manager.createWorkspaceInGroup(groupId: groupId))
        unnamed.applyProcessTitle("zz")
        manager.setCustomTitle(tabId: unnamed.id, title: "b")
        manager.clearCustomTitle(tabId: unnamed.id)
        unnamed.applyProcessTitle("0 live")
        #expect(memberTitles == ["Header", "a", "c", "e", "0 live"])
        let data = try JSONEncoder().encode(manager.sessionSnapshot(includeScrollback: false))

        let restored = Self.makeManager()
        restored.restoreSessionSnapshot(try JSONDecoder().decode(SessionTabManagerSnapshot.self, from: data))

        #expect(keepsSorted(in: restored))
        #expect(restored.tabs.filter { $0.groupId == groupId }.map(\.id)
            == manager.tabs.filter { $0.groupId == groupId }.map(\.id))
        let first = try #require(restored.tabs.first { $0.title == "a" })
        restored.setCustomTitle(tabId: first.id, title: "y")
        #expect(memberTitles(in: restored).last == "y")
    }

    @Test func anEmptyPinnedGroupKeepsTheOption() throws {
        manager.setWorkspaceGroupPinned(groupId: groupId, isPinned: true)
        for workspace in manager.tabs.filter({ $0.groupId == groupId }) {
            manager.closeWorkspace(workspace, recordHistory: false)
        }
        #expect(manager.workspaceGroups.first?.isEmpty == true)
        let restored = Self.makeManager()
        restored.restoreSessionSnapshot(manager.sessionSnapshot(includeScrollback: false))
        #expect(keepsSorted(in: restored))
    }

    @Test func theFieldIsWrittenOnlyWhileTheOptionIsOn() throws {
        func fields() throws -> [String: Any] {
            let group = try #require(manager.sessionSnapshot(includeScrollback: false).workspaceGroups?.first)
            return try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(group)) as? [String: Any])
        }
        #expect(try fields()["keepsSortedByName"] as? Bool == true)
        manager.workspaceGrouping.setWorkspaceGroupKeepsSortedByName(groupId: groupId, keepsSorted: false)
        let older = try fields()
        #expect(older["keepsSortedByName"] == nil)
        let decoded = try JSONDecoder().decode(
            SessionWorkspaceGroupSnapshot.self, from: JSONSerialization.data(withJSONObject: older)
        )
        #expect(decoded.keepsSortedByName == nil)
        let restored = Self.makeManager()
        restored.restoreSessionSnapshot(manager.sessionSnapshot(includeScrollback: false))
        #expect(!keepsSorted(in: restored))
        #expect(restored.workspaceGroups.map(\.id) == [groupId])
    }

    @Test func autosaveNoticesTheOption() {
        let on = manager.sessionAutosaveFingerprint()
        manager.workspaceGrouping.setWorkspaceGroupKeepsSortedByName(groupId: groupId, keepsSorted: false)
        #expect(manager.sessionAutosaveFingerprint() != on)
    }
}
