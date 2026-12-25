import AppKit
import CmuxCore
import CmuxFoundation
import CmuxSettings
import CmuxSidebar
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@MainActor
@Suite(.serialized)
final class SavedWorkspaceGroupCloseTests {
    struct BusyCase: Sendable, CustomTestStringConvertible {
        var atPrompt = false
        var asleep = false
        var agent: AgentHibernationLifecycleState?
        var record: AgentHibernationLifecycleState?
        var warns = false
        let busy: Bool

        var testDescription: String {
            "prompt=\(atPrompt) asleep=\(asleep) agent=\(agent?.rawValue ?? "none")"
                + " record=\(record?.rawValue ?? "none") warns=\(warns)"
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
        // An agent that just started or resumed is unknown until its first turn.
        BusyCase(agent: .unknown, busy: true),
        BusyCase(agent: .unknown, record: .unknown, busy: true),
        BusyCase(agent: .unknown, record: .running, busy: true),
        BusyCase(agent: .unknown, record: .backgroundWorkPending, busy: true),
        BusyCase(agent: .unknown, record: .idle, warns: true, busy: false),
        BusyCase(agent: .unknown, record: .needsInput, warns: true, busy: false),
        // The record says nothing about a state that the app knows.
        BusyCase(agent: .running, record: .idle, busy: true),
        BusyCase(agent: .backgroundWorkPending, record: .idle, busy: true),
        BusyCase(agent: .idle, record: .running, warns: true, busy: false),
        BusyCase(agent: .needsInput, record: .running, warns: true, busy: false),
        BusyCase(record: .idle, warns: true, busy: true),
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
            recordedAgentState: example.record,
            warnsOnClose: example.warns
        ) == example.busy)
    }

    @Test func reviewReadsAgentAndShellStateFromTabsAndTheDock() throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        let panelId = try #require(workspace.focusedPanelId)
        func busyCount() -> Int? { closeReview(groupId, in: manager)?.busy.count }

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

    @Test func theCallersCommandIsLeftOutInTheDockToo() throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let dock = workspace.requiredDockSplitForTesting
        let pane = try #require(dock.bonsplitController.allPaneIds.first)
        let panelId = try #require(dock.newSurface(kind: .terminal, inPane: pane))
        func busyPanelIds(caller: UUID?) -> [UUID] {
            workspace.savedGroupBusyTabs(agentIndex: nil, callerPanelId: caller).map(\.panelId)
        }

        dock.setAgentLifecycle(key: "codex", panelId: panelId, lifecycle: .running)
        dock.updatePanelShellActivityState(panelId: panelId, state: .commandRunning)
        #expect(busyPanelIds(caller: panelId) == [panelId])
        dock.clearAgentLifecycle(key: "codex", panelId: panelId)
        let terminal = try #require(dock.panels[panelId] as? TerminalPanel)
        terminal.surface.setNeedsConfirmCloseOverrideForTesting(true)
        defer { terminal.surface.setNeedsConfirmCloseOverrideForTesting(nil) }
        #expect(busyPanelIds(caller: nil) == [panelId])
        #expect(busyPanelIds(caller: panelId).isEmpty)
    }

    /// The group changes during the first save, so the caller is checked twice more.
    @Test(arguments: [false, true])
    func theCallerIsLeftOutOfEveryCheckAfterASave(agentStarts: Bool) async throws {
        let manager = makeTabManager(workspaces: 3)
        let caller = manager.tabs[1]
        let groupId = try makeGroup(in: manager, Array(manager.tabs[1...2]))
        let panelId = try #require(caller.focusedPanelId)
        caller.updatePanelShellActivityState(panelId: panelId, state: .commandRunning)
        #expect(closeReview(groupId, in: manager)?.busy.map(\.panelId) == [panelId])
        host.whileSaving = {
            manager.renameWorkspaceGroup(groupId: groupId, name: "Renamed")
            if agentStarts { caller.setAgentLifecycle(key: "codex", panelId: panelId, lifecycle: .running) }
        }

        do {
            let result = try await controller.close(
                groupId: groupId, in: manager, approval: .none, callerPanelId: panelId
            )
            #expect(!agentStarts)
            #expect(result.closedWorkspaceCount == 2)
            #expect(try await store.load(id: groupId).name == "Renamed")
        } catch SavedWorkspaceGroupError.needsConfirmation(let review) {
            #expect(agentStarts)
            #expect(review.busy.map(\.panelId) == [panelId])
            #expect(manager.tabs.count == 3)
            #expect(savedFileNames().isEmpty)
        }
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

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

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
        #expect(review.busy == [.init(
            workspaceId: workspace.id, panelId: panelId, workspaceTitle: "Server", tabTitle: "make run"
        )])
        #expect(review.unsavable.isEmpty)
        #expect(review.workspaceCount == 1)
        #expect(manager.tabs.count == 2)
        #expect(savedFileNames().isEmpty)

        // A new title is still the same work.
        workspace.setPanelCustomTitle(panelId: panelId, title: "make run (2)")
        let result = try await controller.close(groupId: groupId, in: manager, approval: .reviewed(review))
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
        #expect(review.unsavable == [.init(workspaceId: remote.id, title: "Build box")])
        #expect(review.workspaceCount == 2)

        let result = try await controller.close(groupId: groupId, in: manager, approval: .reviewed(review))
        let saved = try await store.load(id: groupId)
        #expect(result.closedWorkspaceCount == 2)
        #expect(saved.workspaceCount == 1)
        #expect(saved.snapshot.tabManager.workspaces.map(\.stableId) == [local.stableId])

        let other = makeTabManager(workspaces: 2)
        let remoteOnly = try makeGroup(in: other, [other.tabs[1]])
        makeRemote(other.tabs[1])
        guard case .nothingToSave = await closeError(remoteOnly, in: other, approval: .force) else {
            Issue.record("Expected nothingToSave")
            return
        }
        #expect(other.tabs.count == 2)
    }

    @Test func cloudWorkspaceCannotBeSaved() async throws {
        let manager = makeTabManager(workspaces: 3)
        let (cloud, local) = (manager.tabs[1], manager.tabs[2])
        let groupId = try makeGroup(in: manager, [cloud, local])
        cloud.cloudVMBinding = WorkspaceCloudVMBinding(vmID: "saved-group-test", isBase: false)
        #expect(!cloud.isRemoteWorkspace)

        let review = try #require(closeReview(groupId, in: manager))
        #expect(review.unsavable.map(\.workspaceId) == [cloud.id])

        _ = try await controller.close(groupId: groupId, in: manager, approval: .reviewed(review))
        #expect(try await store.load(id: groupId).snapshot.tabManager.workspaces.map(\.stableId) == [local.stableId])
    }

    @Test func remoteWorkspaceThatJoinsAfterTheReviewNeedsConfirmation() async throws {
        let manager = makeTabManager(workspaces: 3)
        let (local, remote) = (manager.tabs[1], manager.tabs[2])
        let groupId = try makeGroup(in: manager, [local])
        try startWork(in: local)
        let review = try #require(closeReview(groupId, in: manager))
        makeRemote(remote)
        manager.addWorkspaceToGroup(workspaceId: remote.id, groupId: groupId)

        guard case .needsConfirmation(let newReview) = await closeError(
            groupId, in: manager, approval: .reviewed(review)
        ) else {
            Issue.record("Expected a confirmation")
            return
        }
        #expect(newReview.unsavable.map(\.workspaceId) == [remote.id])
        #expect(manager.tabs.count == 3)
        #expect(savedFileNames().isEmpty)

        let result = try await controller.close(groupId: groupId, in: manager, approval: .force)
        #expect(result.closedWorkspaceCount == 2)
        #expect(try await store.load(id: groupId).snapshot.tabManager.workspaces.map(\.stableId) == [local.stableId])
    }

    @Test func secondBusyTabAfterTheReviewNeedsConfirmation() async throws {
        let manager = makeTabManager(workspaces: 3)
        let members = Array(manager.tabs[1...2])
        let groupId = try makeGroup(in: manager, members)
        try startWork(in: members[0])
        let review = try #require(closeReview(groupId, in: manager))
        let second = try startWork(in: members[1])

        guard case .needsConfirmation(let newReview) = await closeError(
            groupId, in: manager, approval: .reviewed(review)
        ) else {
            Issue.record("Expected a confirmation")
            return
        }
        #expect(newReview.busy.count == 2)
        #expect(newReview.busy.contains { $0.panelId == second })
        #expect(manager.tabs.count == 3)

        let result = try await controller.close(groupId: groupId, in: manager, approval: .force)
        #expect(result.closedWorkspaceCount == 2)
    }

    @Test func workThatFinishedAfterTheReviewDoesNotBlock() async throws {
        let manager = makeTabManager(workspaces: 3)
        let members = Array(manager.tabs[1...2])
        let groupId = try makeGroup(in: manager, members)
        let first = try startWork(in: members[0])
        try startWork(in: members[1])
        let review = try #require(closeReview(groupId, in: manager))
        members[0].updatePanelShellActivityState(panelId: first, state: .promptIdle)

        let result = try await controller.close(groupId: groupId, in: manager, approval: .reviewed(review))
        #expect(result.closedWorkspaceCount == 2)
    }

    @Test func reviewListsUnsavedFiles() async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("saved".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        let panel = try #require(workspace.newFilePreviewSurface(inPane: pane, filePath: file.path, focus: true))
        await panel.loadTextContent().value
        #expect(closeReview(groupId, in: manager)?.busy.isEmpty == true)

        panel.updateTextContent("edited")

        #expect(closeReview(groupId, in: manager)?.busy.map(\.panelId) == [panel.id])
    }

    @Test func reviewListsWorkInACanvasWorkspace() throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        let second = try #require(workspace.newTerminalSurface(inPane: pane, focus: false)).id
        workspace.setLayoutMode(.canvas)
        workspace.updatePanelShellActivityState(panelId: second, state: .commandRunning)

        #expect(closeReview(groupId, in: manager)?.busy.map(\.panelId) == [second])
    }

    @Test func closedWorkspacesAreNotInRecentlyClosed() async throws {
        let before = ClosedItemHistoryStore.shared.menuSnapshot().items.map(\.id)
        let manager = makeTabManager(workspaces: 3)
        let groupId = try makeGroup(in: manager, Array(manager.tabs[1...2]))

        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(manager.tabs.count == 1)
        #expect(ClosedItemHistoryStore.shared.menuSnapshot().items.map(\.id) == before)
    }

    // MARK: The window

    @Test func wholeWindowGroupClosesTheWindow() async throws {
        let manager = makeTabManager(workspaces: 2)
        let groupId = try makeGroup(in: manager, manager.tabs)
        host.windowCanClose = true

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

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

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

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

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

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

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(!result.closedWindow)
        #expect(manager.workspaceGroups.map(\.id) == [emptyGroupId])
        #expect(manager.tabs.count == 1)
    }

    @Test func groupStillClosesWhenItsWindowDoesNot() async throws {
        let manager = makeTabManager(workspaces: 2)
        let groupId = try makeGroup(in: manager, manager.tabs)
        host.windowCanClose = true
        host.windowCloseSucceeds = false

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

        let saved = try await store.load(id: groupId)
        #expect(!result.closedWindow)
        #expect(result.closedWorkspaceCount == 2)
        #expect(!saved.closedItsWindow)
        #expect(saved.snapshot.frame == nil)
        #expect(saved.workspaceCount == 2)
        #expect(manager.workspaceGroups.isEmpty)
        #expect(manager.tabs.count == 1)
    }

    // MARK: Changes during the save

    @Test func workspaceAddedDuringTheSaveStaysOpen() async throws {
        let manager = makeTabManager(workspaces: 2)
        let members = manager.tabs
        let groupId = try makeGroup(in: manager, members)
        host.windowCanClose = true
        var joined: Workspace?
        host.whileSaving = {
            joined = manager.createWorkspaceInGroup(groupId: groupId, select: false)
        }

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

        let workspace = try #require(joined)
        try await expectOnlySaved(members, of: groupId, result: result)
        #expect(manager.tabs.map(\.id) == [workspace.id])
        #expect(workspace.groupId == nil)
        #expect(manager.workspaceGroups.isEmpty)
    }

    enum Joiner: CaseIterable { case idle, busy, remote }

    @Test(arguments: Joiner.allCases)
    func workspaceDraggedInDuringTheSaveStaysOpen(_ joiner: Joiner) async throws {
        let manager = makeTabManager(workspaces: 3)
        let (joining, members) = (manager.tabs[0], Array(manager.tabs[1...2]))
        let groupId = try makeGroup(in: manager, members)
        switch joiner {
        case .idle: break
        case .busy: try startWork(in: joining)
        case .remote: makeRemote(joining)
        }
        host.windowCanClose = true
        var joinedGroup = false
        host.whileSaving = {
            manager.addWorkspaceToGroup(workspaceId: joining.id, groupId: groupId)
            joinedGroup = joining.groupId == groupId
        }

        // The joiner does not close, so its work needs no confirmation.
        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(joinedGroup)
        try await expectOnlySaved(members, of: groupId, result: result)
        #expect(manager.tabs.map(\.id) == [joining.id])
        #expect(joining.groupId == nil)
        #expect(joining.panels.isEmpty == false)
        #expect(manager.workspaceGroups.isEmpty)
    }

    @Test func workspaceThatJoinsBeforeTheFirstSaveIsAMember() async throws {
        let manager = makeTabManager(workspaces: 3)
        let (first, joining) = (manager.tabs[1], manager.tabs[2])
        let groupId = try makeGroup(in: manager, [first])
        try startWork(in: joining)
        host.whileLoadingIndexes = { manager.addWorkspaceToGroup(workspaceId: joining.id, groupId: groupId) }

        guard case .needsConfirmation(let review) = await closeError(groupId, in: manager) else {
            Issue.record("Expected a confirmation")
            return
        }
        #expect(review.busy.map(\.workspaceId) == [joining.id])

        let result = try await controller.close(groupId: groupId, in: manager, approval: .reviewed(review))
        #expect(result.closedWorkspaceCount == 2)
        #expect(try await store.load(id: groupId).workspaceCount == 2)
    }

    @Test func memberThatLeavesAndComesBackStaysOpen() async throws {
        let manager = makeTabManager(workspaces: 3)
        let members = Array(manager.tabs[1...2])
        let groupId = try makeGroup(in: manager, members)
        let anchorId = try #require(manager.workspaceGroups.first).anchorWorkspaceId
        let staying = try #require(members.first { $0.id == anchorId })
        let returning = try #require(members.first { $0.id != anchorId })
        host.interruptsEverySave = true
        host.whileSaving = { [host] in
            if returning.groupId == groupId {
                manager.removeWorkspaceFromGroup(workspaceId: returning.id)
            } else {
                manager.addWorkspaceToGroup(workspaceId: returning.id, groupId: groupId)
                host.whileSaving = nil
            }
        }

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

        try await expectOnlySaved([staying], of: groupId, result: result)
        #expect(manager.tabs.contains { $0 === returning })
        #expect(returning.groupId == nil)
        #expect(manager.workspaceGroups.isEmpty)
    }

    @Test func groupWithOnlyJoinersLeftStaysOpen() async throws {
        let manager = makeTabManager(workspaces: 3)
        let (member, joining) = (manager.tabs[1], manager.tabs[2])
        let groupId = try makeGroup(in: manager, [member])
        host.whileSaving = {
            manager.addWorkspaceToGroup(workspaceId: joining.id, groupId: groupId)
            // Taking the anchor out would ungroup everything.
            manager.setWorkspaceGroupAnchor(groupId: groupId, workspaceId: joining.id)
            manager.removeWorkspaceFromGroup(workspaceId: member.id)
        }

        guard case .changedWhileSaving = await closeError(groupId, in: manager) else {
            Issue.record("Expected changedWhileSaving")
            return
        }
        #expect(manager.tabs.count == 3)
        #expect(joining.groupId == groupId)
        #expect(savedFileNames().isEmpty)
    }

    @Test func pinnedGroupThatEmptiesDuringTheSaveIsSavedEmpty() async throws {
        let manager = makeTabManager(workspaces: 3)
        let other = makeTabManager(workspaces: 1)
        let (outside, members) = (manager.tabs[0], Array(manager.tabs[1...2]))
        let groupId = try makeGroup(in: manager, members)
        manager.setWorkspaceGroupPinned(groupId: groupId, isPinned: true)
        host.whileSaving = {
            for member in members {
                guard let moved = manager.detachWorkspace(tabId: member.id) else { continue }
                other.attachWorkspace(moved, select: false)
            }
        }

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

        let saved = try await store.load(id: groupId)
        #expect(result.closedWorkspaceCount == 0)
        #expect(saved.workspaceCount == 0)
        #expect(saved.snapshot.tabManager.workspaces.isEmpty)
        #expect(saved.snapshot.tabManager.workspaceGroups?.first?.anchorIsEmpty == true)
        #expect(manager.workspaceGroups.isEmpty)
        #expect(manager.tabs.map(\.id) == [outside.id])
        #expect(members.allSatisfy { member in other.tabs.contains { $0 === member } && !member.panels.isEmpty })
    }

    @Test func failedSecondSaveRestoresTheEarlierCopy() async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        var waiting = workspace.sessionSnapshot(includeScrollback: false)
        waiting.stableId = UUID()
        try await saveEarlierCopy(groupId, [waiting])
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        host.whileSaving = { _ = workspace.newTerminalSurface(inPane: pane, focus: false) }
        host.failingSave = 2

        guard case .storage(.writeFailed) = await closeError(groupId, in: manager) else {
            Issue.record("Expected writeFailed")
            return
        }
        #expect(workspace.panels.count == 2)
        #expect(manager.tabs.count == 2)
        #expect(manager.workspaceGroups.map(\.id) == [groupId])
        let restored = try await store.load(id: groupId)
        #expect(restored.name == "Earlier")
        #expect(restored.savedAt == Date(timeIntervalSince1970: 0))
        #expect(restored.snapshot.tabManager.workspaces.map(\.stableId) == [waiting.stableId])
        #expect(host.persistCount == 0)
    }

    @Test func workspaceOpenedBesideTheGroupDuringTheSaveKeepsTheWindow() async throws {
        let manager = makeTabManager(workspaces: 2)
        let groupId = try makeGroup(in: manager, manager.tabs)
        host.windowCanClose = true
        var opened: Workspace?
        host.whileSaving = { opened = manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false) }

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

        let saved = try await store.load(id: groupId)
        #expect(!result.closedWindow)
        #expect(!saved.closedItsWindow)
        #expect(saved.snapshot.frame == nil)
        #expect(saved.workspaceCount == 2)
        #expect(opened != nil)
        #expect(manager.tabs.map(\.id) == [opened?.id])
    }

    @Test func tabOpenedDuringTheSaveIsInTheSavedCopy() async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        host.whileSaving = { _ = workspace.newTerminalSurface(inPane: pane, focus: false) }

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(result.closedWorkspaceCount == 1)
        #expect(try await store.load(id: groupId).snapshot.tabManager.workspaces.first?.panels.count == 2)
    }

    @Test func dockTabOpenedDuringTheSaveIsInTheSavedCopy() async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        host.whileSaving = {
            let dock = workspace.requiredDockSplitForTesting
            guard let pane = dock.bonsplitController.allPaneIds.first else { return }
            _ = dock.newSurface(kind: .terminal, inPane: pane)
        }

        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(try await store.load(id: groupId).snapshot.tabManager.workspaces.first?.dock?.panels.count == 1)
    }

    enum EditDuringSave: CaseIterable { case draft, dockDraft, title, pinnedTab }

    /// Closing keeps no history, so what the user changes meanwhile must be in the copy.
    @Test(arguments: EditDuringSave.allCases)
    func editDuringTheSaveIsInTheSavedCopy(edit: EditDuringSave) async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        let panelId = try #require(workspace.focusedPanelId)
        let terminal = try #require(workspace.panels[panelId] as? TerminalPanel)
        let dock = workspace.requiredDockSplitForTesting
        let dockPane = try #require(dock.bonsplitController.allPaneIds.first)
        let dockPanelId = try #require(dock.newSurface(kind: .terminal, inPane: dockPane))
        dock.updatePanelShellActivityState(panelId: dockPanelId, state: .promptIdle)
        let dockTerminal = try #require(dock.panels[dockPanelId] as? TerminalPanel)
        func write(_ text: String, in terminal: TerminalPanel) {
            terminal.restoreSessionTextBoxDraft(SessionTextBoxInputDraftSnapshot(isActive: true, parts: [.text(text)]))
        }
        write("FIRST", in: terminal)
        write("FIRST", in: dockTerminal)
        host.whileSaving = {
            switch edit {
            case .draft: write("SECOND", in: terminal)
            case .dockDraft: write("SECOND", in: dockTerminal)
            case .title: workspace.setCustomTitle("SECOND")
            case .pinnedTab: workspace.setPanelPinned(panelId: panelId, pinned: true)
            }
        }

        _ = try await controller.close(groupId: groupId, in: manager, approval: .force)

        let saved = try #require(try await store.load(id: groupId).snapshot.tabManager.workspaces.first)
        let panel = try #require(saved.panels.first { $0.id == panelId })
        #expect(panel.terminal?.textBoxDraft?.parts == [.text(edit == .draft ? "SECOND" : "FIRST")])
        #expect(saved.dock?.panels.first?.terminal?.textBoxDraft?.parts
            == [.text(edit == .dockDraft ? "SECOND" : "FIRST")])
        #expect((saved.customTitle == "SECOND") == (edit == .title))
        #expect(panel.isPinned == (edit == .pinnedTab))
    }

    /// A program that keeps updating its title or status must not keep the group open.
    @Test func outputDuringEverySaveDoesNotStopTheClose() async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        let panelId = try startWork(in: workspace)
        var updates = 0
        host.interruptsEverySave = true
        host.whileSaving = {
            updates += 1
            workspace.panelTitles[panelId] = "Working \(updates)"
            workspace.processTitle = "Working \(updates)"
            workspace.statusEntries["codex"] = SidebarStatusEntry(key: "codex", value: "Step \(updates)")
        }

        let result = try await controller.close(groupId: groupId, in: manager, approval: .force)

        #expect(result.closedWorkspaceCount == 1)
        #expect(updates == 1)
    }

    /// An agent's hooks report its session again and again while it works.
    @Test func hookReportsDuringEverySaveDoNotStopTheClose() async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        let panelId = try #require(workspace.focusedPanelId)
        var reports = 0
        func report() {
            reports += 1
            let time = TimeInterval(reports)
            workspace.surfaceResumeBindingsByPanelId[panelId] = SurfaceResumeBindingSnapshot(
                kind: "claude", command: "claude --resume session", checkpointId: "session", source: "agent-hook",
                launchCommand: AgentLaunchCommandSnapshot(
                    launcher: "claude", executablePath: "claude", arguments: ["claude"],
                    workingDirectory: nil, environment: nil, capturedAt: time, source: "process"
                ),
                updatedAt: time
            )
        }
        report()
        host.interruptsEverySave = true
        host.whileSaving = { report() }

        let result = try await controller.close(groupId: groupId, in: manager, approval: .force)

        #expect(result.closedWorkspaceCount == 1)
        #expect(reports == 2)
    }

    /// Each search for processes that misses `ssh` counts toward giving up on
    /// the tab's command. One close is one search.
    @Test(arguments: [false, true])
    func oneMissedSearchKeepsTheSSHCommand(isStarting: Bool) async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        let panelId = try #require(workspace.focusedPanelId)
        workspace.surfaceResumeBindingsByPanelId[panelId] = SurfaceResumeBindingSnapshot(
            kind: "ssh", command: "ssh host", source: "process-detected", updatedAt: 1
        )
        if isStarting {
            workspace.pendingPlainSSHRestorePanelIds.insert(panelId)
        } else {
            workspace.observedPlainSSHPanelIds.insert(panelId)
        }
        host.resumeIndexes = ProcessDetectedResumeIndexes(
            restorableAgentIndex: .empty, surfaceResumeBindingIndex: .empty
        )

        _ = try await controller.close(groupId: groupId, in: manager, approval: .force)

        let saved = try #require(try await store.load(id: groupId).snapshot.tabManager.workspaces.first)
        #expect(saved.panels.first { $0.id == panelId }?.terminal?.resumeBinding?.command == "ssh host")
    }

    @Test func agentThatStartsDuringTheSaveNeedsConfirmation() async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        host.whileSaving = { [self] in _ = try? startWork(in: workspace) }

        guard case .needsConfirmation(let review) = await closeError(groupId, in: manager) else {
            Issue.record("Expected a confirmation")
            return
        }
        #expect(review.busy.count == 1)
        #expect(manager.tabs.count == 2)
        #expect(manager.workspaceGroups.count == 1)
        // The group had no saved copy before, so it has none now.
        #expect(savedFileNames().isEmpty)
        #expect(host.persistCount == 0)
    }

    @Test func canceledCloseRestoresTheEarlierCopy() async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        var waiting = workspace.sessionSnapshot(includeScrollback: false)
        waiting.stableId = UUID()
        try await saveEarlierCopy(groupId, [waiting])
        host.whileSaving = { [self] in _ = try? startWork(in: workspace) }

        guard case .needsConfirmation = await closeError(groupId, in: manager) else {
            Issue.record("Expected a confirmation")
            return
        }
        let restored = try await store.load(id: groupId)
        #expect(restored.name == "Earlier")
        #expect(restored.savedAt == Date(timeIntervalSince1970: 0))
        #expect(restored.snapshot.tabManager.workspaces.map(\.stableId) == [waiting.stableId])
    }

    @Test func groupThatKeepsChangingStaysOpen() async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        host.interruptsEverySave = true
        host.whileSaving = { _ = workspace.newTerminalSurface(inPane: pane, focus: false) }

        guard case .changedWhileSaving = await closeError(groupId, in: manager, approval: .force) else {
            Issue.record("Expected changedWhileSaving")
            return
        }
        #expect(workspace.panels.count == 4)
        #expect(manager.tabs.count == 2)
        #expect(manager.workspaceGroups.count == 1)
        #expect(savedFileNames().isEmpty)
    }

    @Test func workspaceThatLeavesDuringTheSaveStaysOpen() async throws {
        let manager = makeTabManager(workspaces: 4)
        let other = makeTabManager(workspaces: 1)
        let members = Array(manager.tabs[1...3])
        let outside = manager.tabs[0].id
        let groupId = try makeGroup(in: manager, members)
        let anchorId = try #require(manager.workspaceGroups.first).anchorWorkspaceId
        let anchor = try #require(members.first { $0.id == anchorId })
        let leaving = members.filter { $0.id != anchorId }
        var moved: Workspace?
        host.whileSaving = {
            manager.removeWorkspaceFromGroup(workspaceId: leaving[0].id)
            moved = manager.detachWorkspace(tabId: leaving[1].id)
            if let moved { other.attachWorkspace(moved, select: false) }
        }

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(result.closedWorkspaceCount == 1)
        #expect(Set(manager.tabs.map(\.id)) == [outside, leaving[0].id])
        #expect(leaving[0].groupId == nil)
        #expect(other.tabs.contains { $0 === moved })
        #expect(moved?.panels.isEmpty == false)
        #expect(try await store.load(id: groupId).snapshot.tabManager.workspaces.map(\.stableId) == [anchor.stableId])
    }

    @Test func workspaceThatMovesAwayLeavesTheCopy() async throws {
        let manager = makeTabManager(workspaces: 3)
        let other = makeTabManager(workspaces: 1)
        let members = Array(manager.tabs[1...2])
        let groupId = try makeGroup(in: manager, members)
        let anchorId = try #require(manager.workspaceGroups.first).anchorWorkspaceId
        let moving = try #require(members.first { $0.id != anchorId })
        var earlier = moving.sessionSnapshot(includeScrollback: false)
        earlier.customTitle = "Earlier copy"
        try await saveEarlierCopy(groupId, [earlier])
        host.whileSaving = {
            if let moved = manager.detachWorkspace(tabId: moving.id) { other.attachWorkspace(moved, select: false) }
        }

        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)

        let saved = try await store.load(id: groupId).snapshot.tabManager.workspaces
        #expect(saved.map(\.stableId) == members.filter { $0 !== moving }.map(\.stableId))
        #expect(other.tabs.contains { $0 === moving })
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

        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)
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

        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)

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

        guard case .storage(let error) = await closeError(groupId, in: manager, approval: .force) else {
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

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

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
        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)
        #expect(try await store.load(id: groupId).workspaceCount == 128)
    }

    /// A snapshot holds 512 tabs and drops the rest.
    @Test(arguments: [false, true])
    func moreThan512TabsIsRefused(inDock: Bool) async throws {
        let manager = makeTabManager(workspaces: 2)
        let workspace = manager.tabs[1]
        let groupId = try makeGroup(in: manager, [workspace])
        let panel = try #require(workspace.focusedPanelId.flatMap { workspace.panels[$0] })
        let dock = workspace.requiredDockSplitForTesting
        let extra = (0..<513).map { _ in UUID() }
        for id in inDock ? extra : Array(extra.dropLast()) {
            if inDock { dock.panels[id] = panel } else { workspace.panels[id] = panel }
        }
        defer { for id in extra { workspace.panels[id] = nil; dock.panels[id] = nil } }

        let error = await closeError(groupId, in: manager, approval: .force)

        #expect(error.map { String(describing: $0) } == "tooManyTabs(limit: 512)")
        #expect(manager.tabs.count == 2)
        #expect(savedFileNames().isEmpty)
    }

    /// The file decodes, but holds no group or another one. Only deleting it can lose what it has.
    @Test(arguments: [false, true])
    func copyOfAnotherGroupIsNotListedAsReadableOrOverwritten(hasOtherGroup: Bool) async throws {
        let manager = makeTabManager(workspaces: 2)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]])
        try await saveEarlierCopy(
            groupId, [manager.tabs[1].sessionSnapshot(includeScrollback: false)],
            groupIds: hasOtherGroup ? [UUID()] : []
        )
        let file = folder.appendingPathComponent("\(groupId.uuidString).json")
        let contents = try Data(contentsOf: file)

        #expect(try await controller.listings().map(\.isReadable) == [false])
        guard case .storage(.unreadable(groupId)) = await closeError(groupId, in: manager) else {
            Issue.record("Expected an unreadable copy")
            return
        }
        #expect(try Data(contentsOf: file) == contents)
        #expect(manager.tabs.count == 2)

        try await controller.delete(id: groupId)
        #expect(savedFileNames().isEmpty)
    }

    @Test func missingGroupIsNotFound() async throws {
        let manager = makeTabManager(workspaces: 1)
        guard case .groupNotFound = await closeError(UUID(), in: manager) else {
            Issue.record("Expected groupNotFound")
            return
        }
    }

    @Test func listsAndDeletesSavedGroups() async throws {
        #expect(try await controller.listings().isEmpty)
        let manager = makeTabManager(workspaces: 2)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]], name: "Tribe")
        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)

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

    // MARK: Which earlier workspaces stay in the copy

    @Test func closeAndSaveDropsClosedWorkspaces() async throws {
        let (manager, groupId) = try await openSavedGroup(["A", "B"])
        manager.closeWorkspace(try workspace("B", in: manager), recordHistory: false)

        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(try await savedNames(groupId) == ["A"])
    }

    @Test func closeAndSaveKeepsWhatNeverOpened() async throws {
        let (manager, groupId) = try await openSavedGroup(["A", "C"], neverOpened: ["B"])
        manager.closeWorkspace(try workspace("C", in: manager), recordHistory: false)

        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(try await savedNames(groupId) == ["A", "B"])
    }

    /// The workspace closes after the first round has saved it.
    @Test func workspaceClosedDuringTheSaveLeavesTheCopy() async throws {
        let (manager, groupId) = try await openSavedGroup(["A", "B"])
        let closing = try workspace("B", in: manager)
        host.whileSaving = { manager.closeWorkspace(closing, recordHistory: false) }

        let result = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(result.closedWorkspaceCount == 1)
        #expect(try await savedNames(groupId) == ["A"])
    }

    @Test func closeAndSaveReplacesAnEarlierVersion() async throws {
        let (manager, groupId) = try await openSavedGroup(["A"], neverOpened: ["B"], ignoresCopy: true)

        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(try await savedNames(groupId) == ["A"])
        #expect(try await store.load(id: groupId).name == "Group")
    }

    /// The last workspace of a pinned group closed. A copy never becomes empty through that.
    @Test(arguments: [false, true])
    func emptyGroupKeepsTheWorkspacesOfItsCopy(ignoresCopy: Bool) async throws {
        let (manager, groupId) = try await openSavedGroup(["A"], ignoresCopy: ignoresCopy)
        manager.setWorkspaceGroupPinned(groupId: groupId, isPinned: true)
        manager.closeWorkspace(try workspace("A", in: manager), recordHistory: false)
        #expect(manager.workspaceGroups.first?.isEmpty == true)
        var copy = try await store.load(id: groupId)
        let header = copy.snapshot.tabManager.workspaces[0].workspaceId
        copy.snapshot.tabManager.workspaceGroups?[0].anchorWorkspaceId = header
        copy.snapshot.tabManager.workspaceGroups?[0].anchorMemberIndex = 0
        copy.snapshot.tabManager.workspaceGroups?[0].anchorWorkspaceProvenance = "generated"
        try await store.save(copy)

        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)

        let saved = try await store.load(id: groupId)
        #expect(saved.workspaceCount == 1)
        #expect(saved.snapshot.tabManager.workspaces.map(\.customTitle) == ["A"])
        #expect(manager.workspaceGroups.isEmpty)
        // An empty group has no header of its own.
        let group = try #require(saved.snapshot.tabManager.workspaceGroups?.first)
        #expect(group.anchorWorkspaceId == header)
        #expect(group.anchorMemberIndex == 0)
        #expect(group.anchorWorkspaceProvenance == "generated")
        // An earlier version has no say in what the copy is called.
        #expect(saved.name == (ignoresCopy ? "Earlier" : "Group"))
    }

    /// It is open, so it did not leave the group.
    @Test func workspaceThatCannotBeSavedKeepsItsEarlierContents() async throws {
        let (manager, groupId) = try await openSavedGroup(["A", "B"])
        makeRemote(try workspace("B", in: manager))

        _ = try await controller.close(groupId: groupId, in: manager, approval: .force)

        #expect(try await savedNames(groupId) == ["A", "B"])
    }

    @Test(arguments: [false, true])
    func failedCloseRestoresTheExactCopy(ignoresCopy: Bool) async throws {
        let (manager, groupId) = try await openSavedGroup(["A"], neverOpened: ["B"], ignoresCopy: ignoresCopy)
        let member = try workspace("A", in: manager)
        let file = folder.appendingPathComponent("\(groupId.uuidString).json")
        // The keys of a saved file have no fixed order.
        func contents() throws -> NSDictionary? {
            try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary
        }
        let earlier = try #require(try contents())
        let pane = try #require(member.bonsplitController.allPaneIds.first)
        host.whileSaving = { _ = member.newTerminalSurface(inPane: pane, focus: false) }
        host.failingSave = 2

        guard case .storage(.writeFailed) = await closeError(groupId, in: manager) else {
            Issue.record("Expected writeFailed")
            return
        }
        #expect(controller.saver.presence.writtenSinceLaunch == [groupId])
        #expect(try contents() == earlier)
        #expect(manager.workspaceGroups.map(\.ignoresSavedCopy) == [ignoresCopy])
        #expect(controller.saver.presence.savedIds == [groupId])
    }

    /// Automatic saves only cover groups that are known to have a copy.
    @Test func theSaverLearnsWhatClosingWroteAndTookBack() async throws {
        let manager = makeTabManager(workspaces: 3)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]])
        let member = manager.tabs[1]
        host.whileSaving = { [self] in _ = try? startWork(in: member) }
        guard case .needsConfirmation = await closeError(groupId, in: manager) else {
            Issue.record("Expected a confirmation")
            return
        }
        #expect(savedFileNames().isEmpty)
        #expect(controller.saver.presence.savedIds.isEmpty)
        #expect(controller.saver.presence.writtenSinceLaunch.isEmpty)

        _ = try await controller.close(groupId: groupId, in: manager, approval: .force)
        #expect(controller.saver.presence.savedIds == [groupId])
        #expect(controller.saver.presence.writtenSinceLaunch == [groupId])

        let current = try #require(try await controller.listings().first?.revision)
        try await saveEarlierCopy(groupId, [])
        do {
            try await controller.delete(id: groupId, revision: current)
            Issue.record("Expected an error")
        } catch SavedWorkspaceGroupError.storage(let error) {
            #expect(error == .changed(groupId))
        }
        #expect(controller.saver.presence.savedIds == [groupId])
        try await controller.delete(id: groupId)
        #expect(controller.saver.presence.savedIds.isEmpty)
    }

    /// Nothing noted the group before, so the close has to do it.
    @Test func workspaceClosedDuringTheFirstSearchLeavesTheCopy() async throws {
        let (manager, groupId) = try await openSavedGroup(["A", "B"], isNoted: false)
        let closing = try workspace("B", in: manager)
        host.whileLoadingIndexes = { [host] in
            host.whileLoadingIndexes = {}
            manager.closeWorkspace(closing, recordHistory: false)
        }

        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(try await savedNames(groupId) == ["A"])
    }

    /// It joins before the first save and closes during it, so only that round can see it.
    @Test func workspaceThatJoinsAndClosesDuringTheCloseLeavesTheCopy() async throws {
        let (manager, groupId) = try await openSavedGroup(["A"])
        let loose = manager.tabs[0]
        loose.setCustomTitle("Loose")
        try await editEarlierCopy(groupId) { copy in
            copy.snapshot.tabManager.workspaces.append(loose.sessionSnapshot(includeScrollback: false))
        }
        host.whileLoadingIndexes = { [host] in
            host.whileLoadingIndexes = {}
            manager.addWorkspaceToGroup(workspaceId: loose.id, groupId: groupId)
        }
        host.whileSaving = { manager.closeWorkspace(loose, recordHistory: false) }
        // Keeps the window open after both are gone.
        manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false)

        _ = try await controller.close(groupId: groupId, in: manager, approval: .force)

        #expect(try await savedNames(groupId) == ["A"])
    }

    // MARK: What the close cannot see

    /// No search can find a command in a terminal that has not started.
    @Test(arguments: ["tmux", "ssh"], [false, true])
    func commandOfATabThatWasNeverShownStays(kind: String, inDock: Bool) async throws {
        let (manager, groupId, terminal) = try await restoreTab(inDock: inDock) { saved in
            saved.resumeBinding = SurfaceResumeBindingSnapshot(
                kind: kind, command: "true", source: "process-detected", autoResume: false, updatedAt: 1
            )
        }
        host.resumeIndexes = freshIndexes
        // The captures that the app made since launch missed it too.
        for _ in 1...5 {
            _ = manager.sessionSnapshot(includeScrollback: false, surfaceResumeBindingIndex: .empty)
        }

        let result = try await controller.close(groupId: groupId, in: manager, approval: .force)

        #expect(result.closedWorkspaceCount == 1)
        #expect(!terminal.surface.hasLiveSurface)
        #expect(try await savedTerminal(groupId, inDock: inDock)?.resumeBinding?.command == "true")
    }

    @Test(arguments: [false, true])
    func agentOfATabThatNeverStartedIsKeptAndNotReportedAsStopped(inDock: Bool) async throws {
        let (manager, groupId) = try await openSavedGroup(["A"], hasDock: true)
        try await editEarlierCopy(groupId) { copy in
            self.editTerminal(in: &copy, inDock: inDock, self.runAgent)
        }
        host.resumeIndexes = freshIndexes

        let result = try await controller.close(groupId: groupId, in: manager, approval: .force)

        #expect(result.stoppedAgents.isEmpty)
        #expect(try await savedTerminal(groupId, inDock: inDock)?.agent?.sessionId == "saved-session")
    }

    /// The search can take too long. Then finding no agent says nothing, even about a running terminal.
    @Test(arguments: [false, true])
    func agentOfARunningTabStaysOnlyIfTheSearchIsStale(isFresh: Bool) async throws {
        let (manager, groupId) = try await openSavedGroup(["A"])
        try await editEarlierCopy(groupId) { self.editTerminal(in: &$0, inDock: false, self.runAgent) }
        let member = try workspace("A", in: manager)
        let terminal = try #require(member.focusedPanelId.flatMap { member.terminalPanel(for: $0) })
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try #require(window.contentView)
        terminal.hostedView.frame = content.bounds
        content.addSubview(terminal.hostedView)
        window.orderFront(nil)
        terminal.hostedView.setVisibleInUI(true)
        await AppKitTestEventPump().startSurface(terminal.surface)
        try #require(terminal.surface.hasLiveSurface)
        if isFresh { host.resumeIndexes = freshIndexes }

        let result = try await controller.close(groupId: groupId, in: manager, approval: .force)

        #expect(result.stoppedAgents.isEmpty)
        #expect(try await savedTerminal(groupId, inDock: false)?.agent?.sessionId == (isFresh ? nil : "saved-session"))
    }

    /// The text of a Dock terminal cannot be read while it runs a command.
    @Test func scrollbackThatCannotBeReadStays() async throws {
        let (manager, groupId) = try await openSavedGroup(["A"], hasDock: true)
        try await editEarlierCopy(groupId) { copy in
            self.editTerminal(in: &copy, inDock: true) { $0.scrollback = "kept\r\n" }
        }

        _ = try await controller.close(groupId: groupId, in: manager, approval: .force)

        #expect(try await savedTerminal(groupId, inDock: true)?.scrollback == "kept\r\n")
    }

    @Test func headerThatCannotBeSavedStaysTheHeader() async throws {
        let (manager, groupId) = try await openSavedGroup(["A", "B"])
        let header = try #require(manager.workspaceGroupAnchor(for: groupId))
        makeRemote(header)

        _ = try await controller.close(groupId: groupId, in: manager, approval: .force)

        let saved = try await store.load(id: groupId).snapshot.tabManager
        let group = try #require(saved.workspaceGroups?.first)
        #expect(saved.workspaces.count == 2)
        #expect(saved.workspaces.last?.stableId == header.stableId)
        #expect(group.anchorWorkspaceId == header.id)
        #expect(group.anchorMemberIndex == 1)
    }

    /// The copy is about another version of the group.
    @Test func groupThatIgnoresItsCopyTakesNothingFromIt() async throws {
        let (manager, groupId) = try await openSavedGroup(["A"], ignoresCopy: true, hasDock: true)
        try await editEarlierCopy(groupId) { copy in
            for inDock in [false, true] {
                self.editTerminal(in: &copy, inDock: inDock) { terminal in
                    terminal.scrollback = "other\r\n"
                    self.runAgent(in: &terminal)
                }
            }
        }

        _ = try await controller.close(groupId: groupId, in: manager, approval: .force)

        for inDock in [false, true] {
            let terminal = try #require(try await savedTerminal(groupId, inDock: inDock))
            #expect(terminal.agent == nil)
            #expect(terminal.scrollback != "other\r\n")
        }
    }

    // MARK: The closing date

    @Test func groupThatEndsDuringAFailedCloseGetsItsClosingDate() async throws {
        let (manager, groupId) = try await openSavedGroup(["A"])
        host.whileSaving = { manager.ungroupWorkspaceGroup(groupId: groupId) }

        guard case .groupNotFound = await closeError(groupId, in: manager) else {
            Issue.record("Expected groupNotFound")
            return
        }
        #expect(await controller.saver.queue.waitForAll(within: .seconds(30)))

        let saved = try await store.load(id: groupId)
        #expect(saved.savedAt.timeIntervalSinceNow > -60)
        #expect(saved.name == "Earlier")
        #expect(saved.snapshot.tabManager.workspaces.map(\.customTitle) == ["A"])
    }

    /// The close itself already sets the date.
    @Test func closingSetsNoSecondClosingDate() async throws {
        let (manager, groupId) = try await openSavedGroup(["A"])
        // Knows about the copy from the start, as after a launch.
        let controller = SavedWorkspaceGroupController(store: store, host: host)
        controller.saver.noteOpenGroups()

        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(controller.saver.queue.pendingIds.isEmpty)
        controller.saver.noteOpenGroups()
        #expect(controller.saver.queue.pendingIds.isEmpty)
    }

    /// Otherwise the other version's next automatic save would replace what was just saved.
    @Test func otherOpenVersionsIgnoreTheCopyThatClosingWrote() async throws {
        let (manager, groupId) = try await openSavedGroup(["A"], ignoresCopy: true)
        let other = makeTabManager(workspaces: 2)
        other.workspaceGroups = [WorkspaceGroup(
            id: groupId, name: "Other", isCollapsed: false, isPinned: false,
            anchor: .workspace(other.tabs[1].id), customColor: nil, iconSymbol: nil
        )]
        other.tabs[1].groupId = groupId

        _ = try await controller.close(groupId: groupId, in: manager, approval: .none)

        #expect(try await savedNames(groupId) == ["A"])
        #expect(other.workspaceGroups.map(\.ignoresSavedCopy) == [true])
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
        let written = await withCheckedContinuation { continuation in
            writer.persist(
                snapshot,
                removeWhenEmpty: false,
                persistedGeometryData: Data([2]),
                synchronously: false,
                onWritten: { continuation.resume(returning: $0) }
            )
        }

        #expect(written)
        #expect(repository.load(fileURL: nil)?.windows.first?.tabManager.workspaces.count == 1)

        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        let writtenWithoutAFolder = await withCheckedContinuation { continuation in
            writer.persist(
                snapshot,
                removeWhenEmpty: false,
                persistedGeometryData: nil,
                synchronously: false,
                onWritten: { continuation.resume(returning: $0) }
            )
        }
        #expect(!writtenWithoutAFolder)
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
        host.openManagers.append(manager)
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

    /// Makes an open group that has a copy, in a window with one more workspace.
    ///
    /// - Parameters:
    ///   - names: The members. They were seen open, and are in the copy.
    ///   - neverOpened: Workspaces that are only in the copy, after the members.
    ///   - hasDock: Whether each member has a terminal in its Dock.
    ///   - isNoted: Whether the saver has seen the group.
    private func openSavedGroup(
        _ names: [String], neverOpened: [String] = [], ignoresCopy: Bool = false,
        hasDock: Bool = false, isNoted: Bool = true
    ) async throws -> (manager: TabManager, id: UUID) {
        let manager = makeTabManager(workspaces: names.count + 1)
        let members = Array(manager.tabs.dropFirst())
        for (member, name) in zip(members, names) { member.setCustomTitle(name) }
        if hasDock { try members.forEach(addDockTerminal) }
        let groupId = try makeGroup(in: manager, members)
        let waiting = neverOpened.map { name in
            var workspace = members[0].sessionSnapshot(includeScrollback: false)
            workspace.stableId = UUID()
            workspace.customTitle = name
            return workspace
        }
        try await saveEarlierCopy(groupId, members.map { $0.sessionSnapshot(includeScrollback: false) } + waiting)
        if ignoresCopy { manager.workspaceGroups[0].ignoresSavedCopy = true }
        if isNoted { controller.saver.noteOpenGroups() }
        return (manager, groupId)
    }

    /// Restores a saved group with one tab, as a launch does. The tab does not start.
    private func restoreTab(
        inDock: Bool, _ edit: @escaping (inout SessionTerminalPanelSnapshot) -> Void
    ) async throws -> (manager: TabManager, id: UUID, terminal: TerminalPanel) {
        let (source, groupId) = try await openSavedGroup(["A"], hasDock: inDock, isNoted: false)
        let anchorId = source.workspaceGroups[0].anchorWorkspaceId
        try await editEarlierCopy(groupId) { copy in
            copy.snapshot.tabManager.workspaceGroups?[0].anchorWorkspaceId = anchorId
            copy.snapshot.tabManager.workspaceGroups?[0].anchorMemberIndex = 0
            self.editTerminal(in: &copy, inDock: inDock, edit)
        }
        host.openManagers = []
        source.tabs.forEach { $0.teardownAllPanels() }

        let manager = makeTabManager(workspaces: 1)
        manager.restoreSessionSnapshot(try await store.load(id: groupId).snapshot.tabManager)
        manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false)
        let restored = try #require(manager.tabs.first { $0.groupId == groupId })
        let panels = inDock ? restored._dockSplit?.panels : restored.panels
        let terminal = try #require(panels?.values.first as? TerminalPanel)
        try #require(!terminal.surface.hasLiveSurface)
        return (manager, groupId, terminal)
    }

    private func addDockTerminal(to workspace: Workspace) throws {
        let dock = workspace.requiredDockSplitForTesting
        let pane = try #require(dock.bonsplitController.allPaneIds.first)
        let panelId = try #require(dock.newSurface(kind: .terminal, inPane: pane))
        dock.updatePanelShellActivityState(panelId: panelId, state: .promptIdle)
    }

    private func editEarlierCopy(_ groupId: UUID, _ edit: (inout SavedSidebarGroup) -> Void) async throws {
        var copy = try await store.load(id: groupId)
        edit(&copy)
        copy.workspaceCount = copy.snapshot.tabManager.workspaces.count
        try await store.save(copy)
    }

    /// Changes the first terminal of the copy's first workspace.
    private func editTerminal(
        in copy: inout SavedSidebarGroup, inDock: Bool, _ edit: (inout SessionTerminalPanelSnapshot) -> Void
    ) {
        var workspace = copy.snapshot.tabManager.workspaces[0]
        var terminal = inDock ? workspace.dock?.panels[0].terminal : workspace.panels[0].terminal
        #expect(terminal != nil)
        if terminal != nil { edit(&terminal!) }
        if inDock { workspace.dock?.panels[0].terminal = terminal } else { workspace.panels[0].terminal = terminal }
        copy.snapshot.tabManager.workspaces[0] = workspace
    }

    private func runAgent(in terminal: inout SessionTerminalPanelSnapshot) {
        terminal.wasAgentRunning = true
        terminal.agent = SessionRestorableAgentSnapshot(
            kind: .codex, sessionId: "saved-session", workingDirectory: "/tmp",
            launchCommand: AgentLaunchCommandSnapshot(
                launcher: "codex", executablePath: "/usr/local/bin/codex", arguments: ["/usr/local/bin/codex"],
                workingDirectory: "/tmp", environment: nil, capturedAt: nil, source: nil
            )
        )
    }

    /// The first terminal of the copy's first workspace.
    private func savedTerminal(_ groupId: UUID, inDock: Bool) async throws -> SessionTerminalPanelSnapshot? {
        let workspace = try #require(try await store.load(id: groupId).snapshot.tabManager.workspaces.first)
        return (inDock ? workspace.dock?.panels : workspace.panels)?.first?.terminal
    }

    /// A search that finished in time and found nothing.
    private var freshIndexes: ProcessDetectedResumeIndexes {
        ProcessDetectedResumeIndexes(restorableAgentIndex: .empty, surfaceResumeBindingIndex: .empty)
    }

    private func workspace(_ name: String, in manager: TabManager) throws -> Workspace {
        try #require(manager.tabs.first { $0.customTitle == name })
    }

    private func savedNames(_ groupId: UUID) async throws -> [String?] {
        try await store.load(id: groupId).snapshot.tabManager.workspaces.map(\.customTitle)
    }

    /// Makes the workspace's focused tab busy and returns its id.
    @discardableResult
    private func startWork(in workspace: Workspace) throws -> UUID {
        let panelId = try #require(workspace.focusedPanelId)
        workspace.updatePanelShellActivityState(panelId: panelId, state: .commandRunning)
        workspace.setAgentLifecycle(key: "codex", panelId: panelId, lifecycle: .running)
        return panelId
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

    /// What closing the group would interrupt or lose now, without hook records.
    private func closeReview(_ groupId: UUID, in manager: TabManager) -> SavedWorkspaceGroupCloseReview? {
        manager.workspaceGrouping.deletionConfirmation(groupId: groupId).map {
            manager.savedGroupCloseReview(of: $0, agentIndex: nil)
        }
    }

    private func closeError(
        _ groupId: UUID,
        in manager: TabManager,
        approval: SavedWorkspaceGroupCloseApproval = .none
    ) async -> SavedWorkspaceGroupError? {
        do {
            _ = try await controller.close(groupId: groupId, in: manager, approval: approval)
            return nil
        } catch {
            return error as? SavedWorkspaceGroupError
        }
    }

    /// - Parameter groupIds: The groups that the copy describes, or `nil` for the one it is named after.
    private func saveEarlierCopy(
        _ groupId: UUID, _ workspaces: [SessionWorkspaceSnapshot], groupIds: [UUID]? = nil
    ) async throws {
        try await store.save(SavedSidebarGroup(
            id: groupId,
            name: "Earlier",
            workspaceCount: workspaces.count,
            savedAt: Date(timeIntervalSince1970: 0),
            closedItsWindow: false,
            snapshot: SessionWindowSnapshot(
                frame: nil,
                display: nil,
                tabManager: SessionTabManagerSnapshot(
                    selectedWorkspaceIndex: nil,
                    workspaces: workspaces,
                    workspaceGroups: (groupIds ?? [groupId]).map {
                        SessionWorkspaceGroupSnapshot(id: $0, name: "Earlier", isCollapsed: false)
                    }
                ),
                sidebar: SessionSidebarSnapshot(isVisible: true, selection: .tabs, width: nil)
            )
        ))
    }

    /// Checks that `members` closed into the saved copy and that the window stayed open.
    private func expectOnlySaved(
        _ members: [Workspace], of groupId: UUID, result: SavedWorkspaceGroupCloseResult
    ) async throws {
        let saved = try await store.load(id: groupId)
        #expect(!result.closedWindow)
        #expect(result.closedWorkspaceCount == members.count)
        #expect(!saved.closedItsWindow)
        #expect(saved.snapshot.frame == nil)
        #expect(saved.workspaceCount == members.count)
        #expect(Set(saved.snapshot.tabManager.workspaces.map(\.stableId)) == Set(members.map(\.stableId)))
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
