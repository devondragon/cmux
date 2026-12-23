import AppKit
import CmuxCore
import CmuxFoundation
import CmuxSettings
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Stands in for the app delegate, so no window closes and no session file is written.
@MainActor
private final class StubSavedWorkspaceGroupHost: SavedWorkspaceGroupHosting {
    static let frame = SessionRectSnapshot(NSRect(x: 10, y: 20, width: 900, height: 600))

    var windowCanClose = false
    var windowCloseSucceeds = true
    var whileLoadingIndexes: () -> Void = {}
    /// Runs once the controller suspends on the store. `windowShell` is called
    /// right before the save, so a task enqueued there runs during the save.
    var whileSaving: (() async -> Void)?
    private(set) var saveInterruption: Task<Void, Never>?
    private(set) var persistCount = 0

    func loadResumeIndexes() async -> ProcessDetectedResumeIndexes {
        await Task.yield()
        whileLoadingIndexes()
        return ProcessDetectedResumeIndexes.cached(restorableAgentIndex: .empty)
    }

    func canCloseWindow(owning manager: TabManager) -> Bool { windowCanClose }

    func closeWindow(owning manager: TabManager) -> Bool {
        guard windowCloseSucceeds else { return false }
        manager.finalizeAllWorkspacesForWindowClose()
        return true
    }

    func windowShell(for manager: TabManager, keepingFrame: Bool) -> SessionWindowSnapshot {
        if let whileSaving {
            saveInterruption = Task { await whileSaving() }
        }
        return SessionWindowSnapshot(
            frame: keepingFrame ? Self.frame : nil,
            display: nil,
            tabManager: SessionTabManagerSnapshot(selectedWorkspaceIndex: nil, workspaces: []),
            sidebar: SessionSidebarSnapshot(isVisible: true, selection: .tabs, width: 240)
        )
    }

    func persistSession() async -> Bool {
        persistCount += 1
        return true
    }
}

@MainActor
@Suite(.serialized)
final class SavedWorkspaceGroupCloseTests {
    struct BusyCase: Sendable, CustomTestStringConvertible {
        var atPrompt = false
        var asleep = false
        var agent: AgentHibernationLifecycleState?
        var warns = false
        let busy: Bool

        var testDescription: String {
            "prompt=\(atPrompt) asleep=\(asleep) agent=\(agent?.rawValue ?? "none") warns=\(warns)"
        }
    }

    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("cmux-saved-group-close-\(UUID().uuidString)", isDirectory: true)
    private let host = StubSavedWorkspaceGroupHost()
    private let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    private let controller: SavedWorkspaceGroupController
    private var managers: [TabManager] = []

    init() {
        store = SavedWorkspaceGroupStore(directory: folder)
        controller = SavedWorkspaceGroupController(store: store, host: host)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Busy rule

    @Test(arguments: [
        BusyCase(agent: .running, busy: true),
        BusyCase(agent: .backgroundWorkPending, busy: true),
        BusyCase(agent: .unknown, busy: true),
        BusyCase(agent: .idle, warns: true, busy: false),
        BusyCase(agent: .needsInput, warns: true, busy: false),
        BusyCase(atPrompt: true, agent: .running, warns: true, busy: false),
        BusyCase(asleep: true, agent: .running, warns: true, busy: false),
        BusyCase(atPrompt: true, warns: true, busy: false),
        BusyCase(asleep: true, warns: true, busy: false),
        BusyCase(warns: true, busy: true),
        BusyCase(busy: false),
    ])
    func busyRule(_ example: BusyCase) {
        #expect(SavedWorkspaceGroupBusyRule().isBusy(
            shellIsAtPrompt: example.atPrompt,
            isAsleep: example.asleep,
            agentState: example.agent,
            warnsOnClose: example.warns
        ) == example.busy)
    }

    @Test func reviewReadsAgentAndShellStateFromTabsAndTheDock() throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        let panelId = try #require(workspace.focusedPanelId)
        func busyCount() -> Int? { controller.closeReview(groupId: groupId, in: manager)?.busy.count }

        workspace.updatePanelShellActivityState(panelId: panelId, state: .commandRunning)
        #expect(busyCount() == 1)
        // A tracked agent's own state replaces the running command.
        workspace.setAgentLifecycle(key: "codex", panelId: panelId, lifecycle: .idle)
        #expect(busyCount() == 0)
        workspace.setAgentLifecycle(key: "codex", panelId: panelId, lifecycle: .running)
        #expect(busyCount() == 1)
        workspace.updatePanelShellActivityState(panelId: panelId, state: .promptIdle)
        #expect(busyCount() == 0)

        let dock = workspace.requiredDockSplitForTesting
        let pane = try #require(dock.bonsplitController.allPaneIds.first)
        let dockPanelId = try #require(dock.newSurface(kind: .terminal, inPane: pane))
        dock.setAgentLifecycle(key: "codex", panelId: dockPanelId, lifecycle: .running)
        dock.updatePanelShellActivityState(panelId: dockPanelId, state: .commandRunning)
        #expect(busyCount() == 1)
        dock.setAgentLifecycle(key: "codex", panelId: dockPanelId, lifecycle: .needsInput)
        #expect(busyCount() == 0)
    }

    // MARK: Closing

    @Test func closeSavesThenRemovesTheGroup() async throws {
        let manager = makeTabManager(workspaces: 5)
        let outside = [manager.tabs[0], manager.tabs[4]]
        let members = Array(manager.tabs[1...3])
        for (index, workspace) in members.enumerated() {
            workspace.setCustomTitle("Member \(index)")
        }
        let groupId = try makeGroup(in: manager, members, name: "Tribe")
        manager.setWorkspaceGroupAnchor(groupId: groupId, workspaceId: members[1].id)
        manager.setWorkspaceGroupColor(groupId: groupId, hex: "#112233")
        manager.setWorkspaceGroupIcon(groupId: groupId, symbol: "star.fill")
        manager.setWorkspaceGroupPinned(groupId: groupId, isPinned: true)
        manager.selectWorkspace(members[2])
        manager.setWorkspaceGroupCollapsed(groupId: groupId, isCollapsed: true)
        let sidebarOrder = manager.tabs.filter { $0.groupId == groupId }
        let anchorId = try #require(manager.workspaceGroups.first { $0.id == groupId }).anchorWorkspaceId
        let selectedId = manager.selectedTabId

        let result = try await controller.close(groupId: groupId, in: manager, confirmed: false)

        let saved = try await store.load(id: groupId)
        let contents = saved.snapshot.tabManager
        let group = try #require(contents.workspaceGroups?.first)
        #expect(contents.workspaceGroups?.count == 1)
        #expect(saved.name == "Tribe")
        #expect(saved.workspaceCount == 3)
        #expect(!saved.closedItsWindow)
        #expect(group.id == groupId)
        #expect(group.name == "Tribe")
        #expect(group.customColor == "#112233")
        #expect(group.iconSymbol == "star.fill")
        #expect(group.isPinned == true)
        #expect(group.isCollapsed)
        #expect(contents.workspaces.map(\.stableId) == sidebarOrder.map(\.stableId))
        #expect(group.anchorMemberIndex == sidebarOrder.firstIndex { $0.id == anchorId })
        #expect(contents.selectedWorkspaceIndex == sidebarOrder.firstIndex { $0.id == selectedId })
        #expect(saved.snapshot.dock == nil)

        #expect(result.closedWorkspaceCount == 3)
        #expect(!result.closedWindow)
        #expect(manager.workspaceGroups.isEmpty)
        #expect(manager.tabs.map(\.id) == outside.map(\.id))
        #expect(host.persistCount == 1)
    }

    @Test func failedSaveClosesNothing() async throws {
        try Data("not a folder".utf8).write(to: folder)
        let manager = makeTabManager(workspaces: 3)
        let groupId = try makeGroup(in: manager, Array(manager.tabs[1...2]))
        let tabs = manager.tabs.map(\.id)
        let groups = manager.workspaceGroups

        let error = await closeError(groupId, in: manager)

        guard case .storage = error else { Issue.record("Unexpected \(String(describing: error))"); return }
        #expect(manager.tabs.map(\.id) == tabs)
        #expect(manager.workspaceGroups == groups)
        #expect(host.persistCount == 0)
    }

    @Test func busyGroupNeedsConfirmation() async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        workspace.setCustomTitle("Server")
        let groupId = try makeGroup(in: manager, [workspace])
        let panelId = try #require(workspace.focusedPanelId)
        workspace.setPanelCustomTitle(panelId: panelId, title: "make run")
        workspace.updatePanelShellActivityState(panelId: panelId, state: .commandRunning)

        let error = await closeError(groupId, in: manager)

        guard case .needsConfirmation(let review) = error else {
            Issue.record("Unexpected \(String(describing: error))")
            return
        }
        #expect(review.busy == [.init(workspaceTitle: "Server", tabTitle: "make run")])
        #expect(review.unsavableWorkspaceTitles.isEmpty)
        #expect(review.workspaceCount == 1)
        #expect(manager.tabs.count == 2)
        #expect(savedFileNames().isEmpty)

        let result = try await controller.close(groupId: groupId, in: manager, confirmed: true)
        #expect(result.closedWorkspaceCount == 1)
        #expect(savedFileNames().count == 1)
    }

    @Test func workThatStartsWhileAgentsAreLookedUpNeedsConfirmation() async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        let panelId = try #require(workspace.focusedPanelId)
        host.whileLoadingIndexes = {
            workspace.updatePanelShellActivityState(panelId: panelId, state: .commandRunning)
            workspace.setAgentLifecycle(key: "codex", panelId: panelId, lifecycle: .running)
        }

        let error = await closeError(groupId, in: manager)

        guard case .needsConfirmation(let review) = error else {
            Issue.record("Unexpected \(String(describing: error))")
            return
        }
        #expect(review.busy.count == 1)
        #expect(manager.tabs.count == 2)
        #expect(savedFileNames().isEmpty)
    }

    @Test func remoteWorkspaceIsNamedAndLeftOut() async throws {
        let manager = makeTabManager(workspaces: 3)
        let (remote, local) = (manager.tabs[1], manager.tabs[2])
        remote.setCustomTitle("Build box")
        let groupId = try makeGroup(in: manager, [remote, local])
        makeRemote(remote)

        guard case .needsConfirmation(let review) = await closeError(groupId, in: manager) else {
            Issue.record("Expected a confirmation")
            return
        }
        #expect(review.unsavableWorkspaceTitles == ["Build box"])
        #expect(review.workspaceCount == 2)

        let result = try await controller.close(groupId: groupId, in: manager, confirmed: true)
        let saved = try await store.load(id: groupId)
        #expect(result.closedWorkspaceCount == 2)
        #expect(saved.workspaceCount == 1)
        #expect(saved.snapshot.tabManager.workspaces.map(\.stableId) == [local.stableId])

        let other = makeTabManager(workspaces: 2)
        let remoteOnly = try makeGroup(in: other, [other.tabs[1]])
        makeRemote(other.tabs[1])
        guard case .nothingToSave = await closeError(remoteOnly, in: other, confirmed: true) else {
            Issue.record("Expected nothingToSave")
            return
        }
        #expect(other.tabs.count == 2)
    }

    @Test func workspaceThatCannotBeSavedAnyMoreStaysOpen() async throws {
        let manager = makeTabManager(workspaces: 3)
        let (first, second) = (manager.tabs[1], manager.tabs[2])
        let groupId = try makeGroup(in: manager, [first, second])
        host.windowCanClose = true
        host.whileLoadingIndexes = { [self] in makeRemote(second) }

        // The caller confirmed a review that did not name `second`.
        let result = try await controller.close(groupId: groupId, in: manager, confirmed: true)

        #expect(result.closedWorkspaceCount == 1)
        #expect(manager.tabs.contains { $0 === second })
        #expect(second.groupId == nil)
        #expect(try await store.load(id: groupId).snapshot.tabManager.workspaces.map(\.stableId) == [first.stableId])
    }

    @Test func closedWorkspacesAreNotInRecentlyClosed() async throws {
        let before = ClosedItemHistoryStore.shared.menuSnapshot().items.map(\.id)
        let manager = makeTabManager(workspaces: 3)
        let groupId = try makeGroup(in: manager, Array(manager.tabs[1...2]))

        _ = try await controller.close(groupId: groupId, in: manager, confirmed: false)

        #expect(manager.tabs.count == 1)
        #expect(ClosedItemHistoryStore.shared.menuSnapshot().items.map(\.id) == before)
    }

    // MARK: The window

    @Test func wholeWindowGroupClosesTheWindow() async throws {
        let manager = makeTabManager(workspaces: 2)
        let groupId = try makeGroup(in: manager, manager.tabs)
        host.windowCanClose = true

        let result = try await controller.close(groupId: groupId, in: manager, confirmed: false)

        let saved = try await store.load(id: groupId)
        #expect(result.closedWindow)
        #expect(result.closedWorkspaceCount == 2)
        #expect(saved.closedItsWindow)
        #expect(saved.snapshot.frame?.width == StubSavedWorkspaceGroupHost.frame.width)
        #expect(manager.tabs.isEmpty)
    }

    @Test func lastWindowStaysOpenWithAFreshWorkspace() async throws {
        let manager = makeTabManager(workspaces: 2)
        let old = Set(manager.tabs.map(\.id))
        let groupId = try makeGroup(in: manager, manager.tabs)

        let result = try await controller.close(groupId: groupId, in: manager, confirmed: false)

        let saved = try await store.load(id: groupId)
        #expect(!result.closedWindow)
        #expect(result.closedWorkspaceCount == 2)
        #expect(!saved.closedItsWindow)
        #expect(saved.snapshot.frame == nil)
        #expect(manager.tabs.count == 1)
        #expect(manager.tabs.first?.groupId == nil)
        #expect(old.isDisjoint(with: manager.tabs.map(\.id)))
        #expect(manager.workspaceGroups.isEmpty)
    }

    @Test func sharedWindowStaysOpen() async throws {
        let manager = makeTabManager(workspaces: 3)
        let outside = manager.tabs[0].id
        let groupId = try makeGroup(in: manager, Array(manager.tabs[1...2]))
        host.windowCanClose = true

        let result = try await controller.close(groupId: groupId, in: manager, confirmed: false)

        let saved = try await store.load(id: groupId)
        #expect(!result.closedWindow)
        #expect(!saved.closedItsWindow)
        #expect(saved.snapshot.frame == nil)
        #expect(manager.tabs.map(\.id) == [outside])
    }

    @Test func windowWithAnEmptyPinnedGroupStaysOpen() async throws {
        let manager = makeTabManager(workspaces: 2)
        let emptyGroupId = try makeEmptyPinnedGroup(in: manager)
        let groupId = try makeGroup(in: manager, manager.tabs)
        host.windowCanClose = true

        let result = try await controller.close(groupId: groupId, in: manager, confirmed: false)

        #expect(!result.closedWindow)
        #expect(manager.workspaceGroups.map(\.id) == [emptyGroupId])
        #expect(manager.tabs.count == 1)
    }

    @Test func groupStillClosesWhenItsWindowDoesNot() async throws {
        let manager = makeTabManager(workspaces: 2)
        let groupId = try makeGroup(in: manager, manager.tabs)
        host.windowCanClose = true
        host.windowCloseSucceeds = false

        let result = try await controller.close(groupId: groupId, in: manager, confirmed: false)

        #expect(!result.closedWindow)
        #expect(result.closedWorkspaceCount == 2)
        #expect(manager.workspaceGroups.isEmpty)
        #expect(manager.tabs.count == 1)
    }

    // MARK: Changes during the save

    @Test func workspaceAddedDuringTheSaveStaysOpen() async throws {
        let manager = makeTabManager(workspaces: 2)
        let groupId = try makeGroup(in: manager, manager.tabs)
        host.windowCanClose = true
        var joined: Workspace?
        host.whileSaving = {
            joined = manager.createWorkspaceInGroup(groupId: groupId, select: false)
        }

        let result = try await controller.close(groupId: groupId, in: manager, confirmed: false)

        let workspace = try #require(joined)
        #expect(!result.closedWindow)
        #expect(result.closedWorkspaceCount == 2)
        #expect(manager.tabs.map(\.id) == [workspace.id])
        #expect(workspace.groupId == nil)
        #expect(manager.workspaceGroups.isEmpty)
        #expect(try await store.load(id: groupId).workspaceCount == 2)
    }

    @Test func workspaceThatLeavesDuringTheSaveClosesOnlyInThisWindow() async throws {
        let manager = makeTabManager(workspaces: 4)
        let other = makeTabManager(workspaces: 1)
        let members = Array(manager.tabs[1...3])
        let outside = manager.tabs[0].id
        let groupId = try makeGroup(in: manager, members)
        let anchorId = try #require(manager.workspaceGroups.first).anchorWorkspaceId
        let leaving = members.filter { $0.id != anchorId }
        var moved: Workspace?
        host.whileSaving = {
            manager.removeWorkspaceFromGroup(workspaceId: leaving[0].id)
            moved = manager.detachWorkspace(tabId: leaving[1].id)
            if let moved { other.attachWorkspace(moved, select: false) }
        }

        let result = try await controller.close(groupId: groupId, in: manager, confirmed: false)

        // Every member is in the saved copy, so closing the one that only left
        // the group loses nothing. The one in another window is out of reach.
        #expect(result.closedWorkspaceCount == 2)
        #expect(manager.tabs.map(\.id) == [outside])
        #expect(other.tabs.contains { $0 === moved })
        #expect(moved?.panels.isEmpty == false)
        #expect(try await store.load(id: groupId).workspaceCount == 3)
    }

    @Test func secondCloseWhileSavingIsRefused() async throws {
        let manager = makeTabManager(workspaces: 2)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]])
        var secondError: SavedWorkspaceGroupError?
        var deleteError: SavedWorkspaceGroupError?
        host.whileSaving = { [self] in
            secondError = await closeError(groupId, in: manager)
            do { try await controller.delete(id: groupId) } catch { deleteError = error as? SavedWorkspaceGroupError }
        }

        _ = try await controller.close(groupId: groupId, in: manager, confirmed: false)
        await host.saveInterruption?.value

        guard case .alreadyInProgress = secondError, case .alreadyInProgress = deleteError else {
            Issue.record("Unexpected \(String(describing: secondError)), \(String(describing: deleteError))")
            return
        }
        #expect(savedFileNames() == ["\(groupId.uuidString).json"])
    }

    // MARK: An earlier saved copy

    @Test func closingKeepsWorkspacesStillWaitingInTheSavedCopy() async throws {
        let manager = makeTabManager(workspaces: 3)
        let open = Array(manager.tabs[1...2])
        let groupId = try makeGroup(in: manager, open)
        var waiting = open[0].sessionSnapshot(includeScrollback: false)
        waiting.stableId = UUID()
        waiting.customTitle = "Waiting"
        try await saveEarlierCopy(groupId, [open[0].sessionSnapshot(includeScrollback: false), waiting])

        _ = try await controller.close(groupId: groupId, in: manager, confirmed: false)

        let saved = try await store.load(id: groupId)
        #expect(saved.workspaceCount == 3)
        #expect(saved.snapshot.tabManager.workspaces.map(\.stableId)
            == [open[0].stableId, open[1].stableId, waiting.stableId])
        #expect(saved.snapshot.tabManager.workspaces.last?.customTitle == "Waiting")
    }

    @Test(arguments: ["damaged", #"{"formatVersion": 99}"#])
    func unreadableEarlierCopyStopsTheClose(contents: String) async throws {
        let manager = makeTabManager(workspaces: 2)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]])
        let file = folder.appendingPathComponent("\(groupId.uuidString).json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)

        guard case .storage(let error) = await closeError(groupId, in: manager, confirmed: true) else {
            Issue.record("Expected a storage error")
            return
        }
        #expect(error == .unreadable(groupId) || error == .newerFormat(groupId))
        #expect(manager.tabs.count == 2)
        #expect(manager.workspaceGroups.count == 1)
        #expect(try String(contentsOf: file, encoding: .utf8) == contents)
    }

    @Test func emptyPinnedGroupCanBeSaved() async throws {
        let manager = makeTabManager(workspaces: 1)
        let groupId = try makeEmptyPinnedGroup(in: manager)
        let tabs = manager.tabs.map(\.id)

        let result = try await controller.close(groupId: groupId, in: manager, confirmed: false)

        let saved = try await store.load(id: groupId)
        #expect(result.closedWorkspaceCount == 0)
        #expect(saved.workspaceCount == 0)
        #expect(saved.snapshot.tabManager.workspaceGroups?.first?.anchorIsEmpty == true)
        #expect(saved.snapshot.tabManager.workspaceGroups?.first?.isPinned == true)
        #expect(manager.workspaceGroups.isEmpty)
        #expect(manager.tabs.map(\.id) == tabs)
    }

    @Test func moreThan128WorkspacesIsRefused() async throws {
        let manager = makeTabManager(workspaces: 2)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]])
        let waiting = (0..<128).map { _ in
            var workspace = manager.tabs[1].sessionSnapshot(includeScrollback: false)
            workspace.stableId = UUID()
            return workspace
        }
        try await saveEarlierCopy(groupId, waiting)

        guard case .tooManyWorkspaces(limit: 128) = await closeError(groupId, in: manager) else {
            Issue.record("Expected tooManyWorkspaces")
            return
        }
        #expect(manager.tabs.count == 2)
        #expect(try await store.load(id: groupId).workspaceCount == 128)

        try await saveEarlierCopy(groupId, Array(waiting.dropLast()))
        _ = try await controller.close(groupId: groupId, in: manager, confirmed: false)
        #expect(try await store.load(id: groupId).workspaceCount == 128)
    }

    @Test func missingGroupIsNotFound() async throws {
        let manager = makeTabManager(workspaces: 1)
        #expect(controller.closeReview(groupId: UUID(), in: manager) == nil)
        guard case .groupNotFound = await closeError(UUID(), in: manager) else {
            Issue.record("Expected groupNotFound")
            return
        }
    }

    @Test func listsAndDeletesSavedGroups() async throws {
        #expect(try await controller.listings().isEmpty)
        let manager = makeTabManager(workspaces: 2)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]], name: "Tribe")
        _ = try await controller.close(groupId: groupId, in: manager, confirmed: false)

        #expect(try await controller.listings().map(\.name) == ["Tribe"])
        try await controller.delete(id: groupId)
        #expect(try await controller.listings().isEmpty)

        do {
            try await controller.delete(id: groupId)
            Issue.record("Expected an error")
        } catch SavedWorkspaceGroupError.storage(let error) {
            #expect(error == .notFound(groupId))
        }
    }

    // MARK: The app's side

    @Test func folderIsNamedAfterTheBundleId() {
        let support = URL(fileURLWithPath: "/support", isDirectory: true)
        func path(_ bundleId: String?) -> String {
            AppDelegate.savedWorkspaceGroupsDirectory(
                bundleIdentifier: bundleId, appSupportDirectory: support, isRunningUnderAutomatedTests: false
            ).path
        }
        #expect(path("com.devondragon.dmux") == "/support/cmux/saved-workspace-groups-com.devondragon.dmux")
        #expect(path("a b/c") == "/support/cmux/saved-workspace-groups-a_b_c")
        #expect(path(" ") == "/support/cmux/saved-workspace-groups-com.cmuxterm.app")
        #expect(path(nil) == path(" "))
        #expect(AppDelegate.savedWorkspaceGroupsDirectory().path
            .hasPrefix(FileManager.default.temporaryDirectory.path))
    }

    @Test func appKeepsItsLastWindowAndWindowsWithDockTabs() throws {
        _ = NSApplication.shared
        let previousAppDelegate = AppDelegate.shared
        let app = AppDelegate()
        defer { AppDelegate.shared = previousAppDelegate }
        let manager = makeTabManager(workspaces: 1)
        let first = registerWindow(for: manager, in: app)
        defer { close(first, in: app) }

        #expect(!app.canCloseWindow(owning: manager))
        #expect(app.windowShell(for: manager, keepingFrame: true).frame?.width == Double(first.window.frame.width))
        let shell = app.windowShell(for: manager, keepingFrame: false)
        #expect(shell.frame == nil)
        #expect(shell.display == nil)
        #expect(shell.configFrames == nil)
        #expect(shell.tabManager.workspaces.isEmpty)

        let second = registerWindow(for: makeTabManager(workspaces: 1), in: app)
        defer { close(second, in: app) }
        #expect(app.canCloseWindow(owning: manager))

        let dock = app.windowDock(forWindowId: first.id)
        let pane = try #require(dock.bonsplitController.allPaneIds.first)
        _ = try #require(dock.newSurface(kind: .terminal, inPane: pane))
        #expect(!app.canCloseWindow(owning: manager))
    }

    @Test(.timeLimit(.minutes(1)))
    func sessionWriteDoesNotBlockObserversOnTheMainQueue() async throws {
        let suiteName = "cmux.tests.saved-groups.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        // The queued geometry write posts this from the writer's queue, which
        // then waits for the main queue.
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { _ in }
        defer { NotificationCenter.default.removeObserver(observer) }
        let repository = SessionSnapshotRepository<AppSessionSnapshot>(
            schemaVersion: SessionSnapshotSchema.currentVersion,
            bundleIdentifier: "saved-groups-test",
            appSupportDirectory: folder
        )
        let writer = SessionSnapshotPersistenceWriter(
            store: repository, queue: DispatchQueue(label: suiteName), defaults: defaults
        )
        let manager = makeTabManager(workspaces: 1)
        var window = host.windowShell(for: manager, keepingFrame: true)
        window.tabManager = manager.sessionSnapshot(includeScrollback: false)
        let snapshot = AppSessionSnapshot(
            version: SessionSnapshotSchema.currentVersion, createdAt: 1, windows: [window]
        )

        writer.persist(nil, removeWhenEmpty: false, persistedGeometryData: Data([1]), synchronously: false)
        let written = await writer.persistAndWait(snapshot, persistedGeometryData: Data([2]))

        #expect(written)
        #expect(repository.load(fileURL: nil)?.windows.first?.tabManager.workspaces.count == 1)

        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        #expect(await writer.persistAndWait(snapshot, persistedGeometryData: nil) == false)
    }

    // MARK: Fixtures

    private func makeTabManager(workspaces count: Int) -> TabManager {
        let suiteName = "cmux.saved-group-close-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = TabManager(
            autoWelcomeIfNeeded: false,
            settings: UserDefaultsSettingsClient(defaults: defaults),
            closeTabWarningDefaults: defaults
        )
        while manager.tabs.count < count {
            manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false)
        }
        for workspace in manager.tabs {
            for panelId in workspace.panels.keys {
                workspace.updatePanelShellActivityState(panelId: panelId, state: .promptIdle)
            }
        }
        managers.append(manager)
        return manager
    }

    private func makeGroup(in manager: TabManager, _ members: [Workspace], name: String = "Group") throws -> UUID {
        try #require(manager.createWorkspaceGroup(name: name, childWorkspaceIds: members.map(\.id)))
    }

    private func makeEmptyPinnedGroup(in manager: TabManager) throws -> UUID {
        let only = try #require(manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false))
        let groupId = try makeGroup(in: manager, [only], name: "Empty")
        manager.setWorkspaceGroupPinned(groupId: groupId, isPinned: true)
        manager.closeWorkspace(only, recordHistory: false)
        #expect(manager.workspaceGroups.first { $0.id == groupId }?.isEmpty == true)
        return groupId
    }

    private func makeRemote(_ workspace: Workspace) {
        workspace.configureRemoteConnection(
            WorkspaceRemoteConfiguration(
                destination: "build.example.com",
                port: nil,
                identityFile: nil,
                sshOptions: [],
                localProxyPort: nil,
                relayPort: nil,
                relayID: nil,
                relayToken: nil,
                localSocketPath: nil,
                terminalStartupCommand: nil
            ),
            autoConnect: false
        )
    }

    private func closeError(
        _ groupId: UUID,
        in manager: TabManager,
        confirmed: Bool = false
    ) async -> SavedWorkspaceGroupError? {
        do {
            _ = try await controller.close(groupId: groupId, in: manager, confirmed: confirmed)
            return nil
        } catch {
            return error as? SavedWorkspaceGroupError
        }
    }

    private func saveEarlierCopy(_ groupId: UUID, _ workspaces: [SessionWorkspaceSnapshot]) async throws {
        try await store.save(SavedSidebarGroup(
            id: groupId,
            name: "Earlier",
            workspaceCount: workspaces.count,
            savedAt: Date(timeIntervalSince1970: 0),
            closedItsWindow: false,
            snapshot: SessionWindowSnapshot(
                frame: nil,
                display: nil,
                tabManager: SessionTabManagerSnapshot(selectedWorkspaceIndex: nil, workspaces: workspaces),
                sidebar: SessionSidebarSnapshot(isVisible: true, selection: .tabs, width: nil)
            )
        ))
    }

    private func savedFileNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    private func registerWindow(for manager: TabManager, in app: AppDelegate) -> (id: UUID, window: NSWindow) {
        let id = UUID()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmux.main.\(id.uuidString)")
        app.registerMainWindow(
            window,
            windowId: id,
            tabManager: manager,
            sidebarState: SidebarState(),
            sidebarSelectionState: SidebarSelectionState(),
            fileExplorerState: FileExplorerState()
        )
        return (id, window)
    }

    private func close(_ registered: (id: UUID, window: NSWindow), in app: AppDelegate) {
        app.unregisterMainWindowContextForTesting(windowId: registered.id)
        registered.window.orderOut(nil)
    }
}
