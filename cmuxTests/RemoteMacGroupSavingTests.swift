import AppKit
import CmuxControlSocket
import CmuxRemoteMac
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: a followed group that is saved, closed, opened again or deleted.
extension MobileHostAuthorizationTests.RemoteMacGroupTests {
    /// Every way to close a group into its copy.
    enum SavingWay: CaseIterable, Sendable {
        case closeAndSave, script, closeAndSaveTheWindow, closeTheWindow, quit
    }

    /// Records the Delete Group question.
    @MainActor
    private final class Prompts: SavedWorkspaceGroupPrompting {
        private(set) var notes: [String?] = []

        func confirmDeleteGroup(name: String, memberCount: Int, deletesSavedCopy: Bool, remoteNote: String?) -> Bool {
            notes.append(remoteNote)
            return true
        }

        func confirmClose(_ review: SavedWorkspaceGroupCloseReview, in window: NSWindow?) async -> Bool { false }
        func confirmDelete(_ rows: [SavedWorkspaceGroupPickerRow], in window: NSWindow?) async -> Bool { false }
        func show(_ message: SavedWorkspaceGroupMessage, in window: NSWindow?) async {
            Issue.record("\(message.title): \(message.text)")
        }
    }

    // MARK: Helpers

    private var saved: RemoteMacTestSavedGroups { laptop.savedGroups }

    private func ids(_ workspaces: [Workspace]) -> Set<String> { Set(workspaces.map(\.id.uuidString)) }

    /// Closes the group into its copy, and checks that this changed nothing on the host.
    private func closeIntoCopy(_ group: UUID, of window: LaptopWindow, _ way: SavingWay = .closeAndSave) async throws {
        let controller = saved.controller, manager = window.manager
        switch way {
        case .closeAndSave:
            #expect(try await !controller.close(groupId: group, in: manager, approval: .none).closedWindow)
        case .script:
            let result = await SavedWorkspaceGroupSocketHandler(controller: controller)
                .run(.close(groupId: group, manager: manager, force: false, callerPanelId: nil))
            guard case .ok = result else {
                Issue.record("\(result)")
                return
            }
        case .closeAndSaveTheWindow:
            manager.closeWorkspace(window.terminals.workspace, recordHistory: false)
            #expect(try await controller.close(groupId: group, in: manager, approval: .none).closedWindow)
        case .closeTheWindow:
            // As the app does it, with the app's own saved groups. Their folder is a temporary one in tests.
            let app = try #require(AppDelegate.shared), appGroups = app.savedWorkspaceGroupController
            _ = try await appGroups.save(groupId: group, in: manager)
            #expect(app.closeMainWindow(windowId: try #require(app.windowId(for: manager))))
            #expect(await appGroups.saver.queue.waitForAll(within: .seconds(30)))
            let copy = try await appGroups.store.load(id: group)
            #expect(copy.closedItsWindow)
            try await saved.store.save(copy)
            #expect(await appGroups.saver.queue.delete(group, revision: nil).value == nil)
        case .quit:
            _ = try await controller.save(groupId: group, in: manager)
            await saved.save(for: .quit)
            #expect(saved.closeWindow(owning: manager))
        }
        #expect(!controller.openGroupIds().contains(group))
    }

    /// Opens the copy in this window. Nothing suspends between the opening and what the caller checks next,
    /// except what the operation itself waits for.
    @discardableResult
    private func openCopy(_ group: UUID, in manager: TabManager? = nil) async throws -> SavedWorkspaceGroupOpenResult {
        try await saved.controller.open(
            ids: [group], destination: .window(manager ?? self.manager), activate: false
        )
    }

    private func followers() -> [WorkspaceGroup] {
        saved.liveManagers().flatMap(\.workspaceGroups).filter { $0.follows != nil }
    }

    // MARK: Saving and opening again

    /// The host changes while the group is closed. Everything applies once the group is open and the host is there.
    @Test(.cleansRecentlyClosed, arguments: SavingWay.allCases, Moment.allCases)
    func aSavedGroupFollowsAgain(_ way: SavingWay, _ moment: Moment) async throws {
        let opened = try await shareThree()
        let window = try LaptopWindow()
        let group = try await follow(opened, in: window)
        for member in opened.members { await waitUntilFilled(member, on: opened.host) }
        let before = tabs(of: opened), hostTitles = titles(in: opened.group), requests = opened.host.requests.all.count

        try await closeIntoCopy(group, of: window, way)
        #expect(laptop.panes(of: opened.host).isEmpty)
        await catchUp(opened)
        await laptop.provider(opened.host)?.layoutSync.waitForIdle()
        #expect(tabs(of: opened) == before)
        #expect(titles(in: opened.group) == hostTitles)
        let record = try #require(try await saved.copy(group).snapshot.followedGroup)
        #expect(record.opened == ids(opened.members))
        #expect(record.dismissed.isEmpty)
        #expect(followers().isEmpty)

        if moment == .away { laptop.hosts.disconnect(opened.id) }
        let docs = opened.members[1]
        let shop = try addToHostGroup("shop", opened)
        close(docs)
        manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop")
        if moment == .connected { await catchUp(opened) }
        #expect(views(of: shop, on: opened.host).isEmpty)

        #expect(try await openCopy(group).openedGroupIds == [group])
        if moment == .away {
            // Placeholders, and nothing is decided without the host.
            #expect(titles(in: group) == ["Website", "docs", "blog"])
            #expect(manager.hostViews(of: laptop.machine(opened.host), in: laptop.catalog).count == 3)
            #expect(try localGroup(group).name == "Website")
            await laptop.connect(opened.id)
        }
        await catchUp(opened)
        #expect(titles(in: group) == ["Website", "blog", "shop"])
        #expect(try localGroup(group).name == "Shop")
        #expect(try followed(group).dismissed.isEmpty)
        for member in [opened.members[0], opened.members[2], shop] {
            await waitUntilFilled(member, on: opened.host)
            #expect(try view(of: member, on: opened.host).groupId == group)
        }
        // It goes on following.
        try await change(opened) { manager.renameWorkspaceGroup(groupId: opened.group, name: "Store") }
        #expect(try localGroup(group).name == "Store")
        #expect(Set(opened.host.requests.all.dropFirst(requests).map(\.method)).isDisjoint(with: Self.changingRequests))
        window.close()
        await tearDown(opened.host)
    }

    /// A workspace of the group is just being opened. It is in the copy, and isn't left beside the group.
    @Test func closingWaitsForWhatIsBeingOpened() async throws {
        let opened = try await shareThree()
        let window = try LaptopWindow()
        let group = try await follow(opened, in: window)
        let shop = try addWorkspace("shop")
        let (started, start) = AsyncStream<Task<SavedWorkspaceGroupCloseResult, any Error>>.makeStream()
        hook.whileOpening(shop) {
            start.yield(Task { try await saved.controller.close(groupId: group, in: window.manager, approval: .none) })
            // The close gets every chance to come first.
            for _ in 0..<200 { await Task.yield() }
        }
        manager.addWorkspaceToGroup(workspaceId: shop.id, groupId: opened.group)
        var closing = started.makeAsyncIterator()
        #expect(try await closing.next()?.value.closedWorkspaceCount == 4)
        await finishPasses(opened.id)

        #expect(views(of: shop, on: opened.host).isEmpty)
        #expect(window.manager.tabs.map(\.id) == [window.terminals.workspace.id])
        let copy = try await saved.copy(group)
        #expect(copy.snapshot.tabManager.workspaces.map(\.customTitle) == ["Website", "docs", "blog", "shop"])
        #expect(copy.snapshot.followedGroup?.opened == ids(opened.members + [shop]))
        #expect(copy.snapshot.followedGroup?.dismissed == [])
        try await openCopy(group)
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["Website", "docs", "blog", "shop"])
        window.close()
        await tearDown(opened.host)
    }

    /// The host changes something while the group is being saved. The pass comes after the close, and finds no group.
    @Test func aPassWaitsUntilTheGroupIsClosed() async throws {
        let opened = try await shareThree()
        let window = try LaptopWindow()
        let group = try await follow(opened, in: window)
        var shop: Workspace?
        saved.whileLoadingIndexes = {
            shop = try? addToHostGroup("shop", opened)
            close(opened.members[1])
            await laptop.wait { laptop.hosts.follower.waitingPasses[opened.id] != nil }
            // It gets every chance to begin, and must not before the group is closed.
            for _ in 0..<200 { await Task.yield() }
            #expect(laptop.hosts.follower.waitingPasses[opened.id] != nil)
        }
        try await closeIntoCopy(group, of: window)
        await catchUp(opened)

        #expect(views(of: try #require(shop), on: opened.host).isEmpty)
        #expect(window.manager.tabs.map(\.id) == [window.terminals.workspace.id])
        let copy = try await saved.copy(group)
        #expect(copy.snapshot.tabManager.workspaces.map(\.customTitle) == ["Website", "docs", "blog"])
        #expect(copy.snapshot.followedGroup?.opened == ids(opened.members))
        #expect(copy.snapshot.followedGroup?.dismissed == [])

        try await openCopy(group)
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["Website", "blog", "shop"])
        window.close()
        await tearDown(opened.host)
    }

    /// The host makes it, but its group is closed here by then.
    @Test func aNewWorkspaceOnItsWayComesWithTheCopy() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        manager.selectWorkspace(shared.workspace)
        hook.answerCreate = { request in
            #expect(await (try? saved.controller.close(groupId: group, in: manager, approval: .none)) != nil)
            return TerminalController.shared.createWorkspaceForPairedMac(request)
        }
        manager.addWorkspaceWithPlus(inGroup: group, placement: .end)
        await laptop.wait { opened.host.requests.successes(of: "workspace.create") == 1 }
        await catchUp(opened)
        let hostMembers = manager.tabs.filter { $0.groupId == opened.group }
        #expect(hostMembers.count == 4)
        let new = try #require(hostMembers.first { member in !opened.members.contains { $0 === member } })
        #expect(laptop.panes(of: opened.host).isEmpty)
        #expect(shared.workspace.cloudPaneCreationFailureStore.failure == nil)
        #expect(manager.selectedTabId == shared.workspace.id)

        try await openCopy(group)
        await finishPasses(opened.id)
        #expect(try view(of: new, on: opened.host).groupId == group)
        #expect(manager.tabs.count { $0.groupId == group } == 4)
        #expect(opened.host.requests.successes(of: "workspace.create") == 1)
        await tearDown(opened.host)
    }

    /// Closed long before, closed a moment before the save, and moved out. All of it stays that way.
    @Test func whatTheUserTookOutStaysOutOfTheCopy() async throws {
        let opened = try await share(["Website", "docs", "blog", "shop"].map { try addWorkspace($0) })
        let group = try await follow(opened)
        _ = try await saved.controller.save(groupId: group, in: manager)
        close(try view(of: opened.members[1], on: opened.host))
        try await change(opened) { manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop") }
        await saved.save()
        let copy = try await saved.copy(group)
        #expect(copy.snapshot.tabManager.workspaces.map(\.customTitle) == ["Website", "blog", "shop"])
        #expect(copy.snapshot.followedGroup == (try followed(group)))
        #expect(copy.snapshot.followedGroup?.dismissed == ids([opened.members[1]]))

        let loose = try view(of: opened.members[3], on: opened.host)
        manager.removeWorkspaceFromGroup(workspaceId: loose.id)
        close(try view(of: opened.members[2], on: opened.host))
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        try await openCopy(group)
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["Website"])
        #expect(loose.groupId == nil)
        #expect(try followed(group).dismissed == ids(Array(opened.members[1...])))
        await tearDown(opened.host)
    }

    /// No pane of the host comes back with the group, so nothing else would tell the follower.
    @Test func aCopyWithOnlyLocalWorkspacesCatchesUp() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let local = try addWorkspace("local")
        manager.addWorkspaceToGroup(workspaceId: local.id, groupId: group)
        for member in opened.members { close(try view(of: member, on: opened.host)) }
        try await change(opened) { manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop") }
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        try await change(opened) { _ = try addToHostGroup("shop", opened) }

        try await openCopy(group)
        await finishPasses(opened.id)
        #expect(Set(titles(in: group)) == ["local", "shop"])
        await tearDown(opened.host)
    }

    @Test func aCopyOfAnUnpairedMacFollowsAfterPairingAgain() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        #expect(try await laptop.hosts.remove(opened.id) == .removedOnBoth)
        _ = try addToHostGroup("shop", opened)

        try await openCopy(group)
        let views = manager.tabs.filter { $0.groupId == group }
        #expect(views.map(\.customTitle) == ["Website", "docs", "blog"])
        for view in views {
            let status = try #require(view.focusedPanelId.flatMap(view.terminalPanel(for:))?.deviceAttachment)
            await laptop.wait { status.blockedReason?.contains("no longer paired") == true }
        }
        #expect(try followed(group).opened == ids(opened.members))
        // Nobody knows the name of that Mac any more.
        #expect(RemoteMacGroupDeletionNote(workspaces: views, catalog: laptop.catalog).text
            == "The remote workspaces keep running where they are.")

        let code = try await opened.host.host.startPairing()
        _ = try await laptop.hosts.pair(address: "studio.local:\(opened.host.preferences.port)", code: code.display)
        await laptop.wait { laptop.entry(opened.id)?.phase == .connected }
        await catchUp(opened)
        #expect(titles(in: group) == ["Website", "docs", "blog", "shop"])
        await tearDown(opened.host)
    }

    /// The host closed everything in a pinned group, so the copy still has its last workspaces. They go away when
    /// it opens. What the user had put into the group stays.
    @Test(arguments: [false, true])
    func whatTheHostClosedGoesAwayFromACopyToo(isClosedMeanwhile: Bool) async throws {
        let opened = try await shareThree()
        let notes = try addWorkspace("notes")
        let group = try await follow(opened)
        try await open(notes, of: opened)
        let own = try view(of: notes, on: opened.host)
        manager.addWorkspaceToGroup(workspaceId: own.id, groupId: group)
        manager.setWorkspaceGroupPinned(groupId: group, isPinned: true)
        _ = try await saved.controller.save(groupId: group, in: manager)
        try await change(opened) {
            close(own)
            for member in opened.members { close(member) }
        }
        #expect(try localGroup(group).isEmpty)
        await saved.save()
        #expect(try await saved.copy(group).snapshot.tabManager.workspaces.map(\.customTitle)
            == ["Website", "docs", "blog", "notes"])

        if isClosedMeanwhile { _ = try await saved.controller.close(groupId: group, in: manager, approval: .none) }
        try await openCopy(group)
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["notes"])
        #expect(notes.panels.count == 1)
        await tearDown(opened.host)
    }

    // MARK: A workspace that doesn't open

    /// Makes one workspace of a copy fail: no split has its tabs any more.
    private func breakWorkspace(_ title: String, in group: UUID) async throws {
        var copy = try await saved.copy(group)
        let index = try #require(copy.snapshot.tabManager.workspaces.firstIndex { $0.customTitle == title })
        copy.snapshot.tabManager.workspaces[index].layout = .pane(
            SessionPaneLayoutSnapshot(panelIds: [UUID()], selectedPanelId: nil)
        )
        try await saved.store.save(copy)
    }

    /// It didn't open, so the user didn't close it, and the host's version of it opens instead. The saved one is
    /// still in the copy, and must not come back beside it.
    @Test func aWorkspaceThatFailsToOpenIsNotTakenForClosed() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        let unbroken = try await saved.copy(group)
        try await breakWorkspace("docs", in: group)

        #expect(try await openCopy(group).missingWorkspaceTitles == ["docs"])
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(try followed(group).dismissed.isEmpty)
        let docs = try view(of: opened.members[1], on: opened.host)

        // It could open now.
        try await saved.store.save(unbroken)
        #expect(try await openCopy(group).missingWorkspaceTitles.isEmpty)
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(try view(of: opened.members[1], on: opened.host) === docs)

        await saved.save()
        #expect(try await saved.copy(group).snapshot.tabManager.workspaces.map(\.stableId)
            == manager.tabs.filter { $0.groupId == group }.map(\.stableId))
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        #expect(try await saved.copy(group).workspaceCount == 3)
        try await openCopy(group)
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        await tearDown(opened.host)
    }

    /// Close and Save writes over the copy itself, without the automatic save.
    @Test func closingDropsAFailedWorkspaceThatIsOpenAgain() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        try await breakWorkspace("docs", in: group)
        try await openCopy(group)
        await finishPasses(opened.id)
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        #expect(try await saved.copy(group).snapshot.tabManager.workspaces.map(\.customTitle) == ["Website", "docs", "blog"])
        await tearDown(opened.host)
    }

    /// What could drop a saved view that didn't open.
    enum Dropping: CaseIterable, Sendable { case automaticSave, closeAndSave, openingAgain }

    /// The open group has only one tab of "docs", in a workspace of the user. That doesn't replace the saved view.
    @Test(arguments: Dropping.allCases)
    func aTabInALocalWorkspaceReplacesNoSavedView(_ dropping: Dropping) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        let own = try addWorkspace("own"), machine = laptop.machine(opened.host)
        _ = try await laptop.catalog.projectGroup(
            try laptop.catalog.remoteWorkspaceGroup(machine: machine, workspaceID: opened.members[1].id.uuidString),
            into: .workspace(id: own.id, placement: .tab), focus: false
        )
        let unbroken = try await saved.copy(group)
        try await breakWorkspace("docs", in: group)
        // So the host's version doesn't open in its place.
        laptop.hosts.disconnect(opened.id)
        #expect(try await openCopy(group).missingWorkspaceTitles == ["docs"])
        manager.addWorkspaceToGroup(workspaceId: own.id, groupId: group)
        #expect(own.panels.count == 2)

        switch dropping {
        case .automaticSave: await saved.save()
        case .closeAndSave:
            _ = try await saved.controller.close(groupId: group, in: manager, approval: .force)
        case .openingAgain:
            try await saved.store.save(unbroken)
            #expect(try await openCopy(group).missingWorkspaceTitles.isEmpty)
            #expect(Set(titles(in: group)) == ["Website", "docs", "blog", "own"])
            #expect(own.panels.count == 2)
        }
        if dropping != .openingAgain {
            #expect(Set(try await saved.copy(group).snapshot.tabManager.workspaces.map(\.customTitle))
                == ["Website", "docs", "blog", "own"])
        }
        close(own)
        await tearDown(opened.host)
    }

    // MARK: Open Group

    /// The copy comes back under its own ID, with what was closed here and what the host has made since.
    @Test(arguments: [false, true])
    func openGroupOpensTheSavedCopy(needsAWindow: Bool) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        close(try view(of: opened.members[1], on: opened.host))
        manager.setWorkspaceGroupColor(groupId: group, hex: "#7A4FD8")
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        #expect(try await saved.copy(group).snapshot.followedGroup?.opened.count == 3)
        try await change(opened) { _ = try addToHostGroup("shop", opened) }
        manager.selectWorkspace(shared.workspace)
        laptop.windows.isEmpty = needsAWindow

        var steps: [[Int]] = []
        let opening = try await openGroup(opened) { steps.append([$0, $1]) }

        #expect(opening == RemoteMacGroupOpening(groupID: group, failed: []))
        #expect(steps == [[0, 2], [1, 2], [2, 2]])
        let target = needsAWindow ? try #require(laptop.windows.made.first) : manager
        #expect(target.tabs.filter { $0.groupId == group }.map(\.customTitle) == ["Website", "docs", "blog", "shop"])
        #expect(target.tabs.count { $0.groupId == nil } == (needsAWindow ? 0 : 1))
        #expect(target.workspaceGroups.first { $0.id == group }?.customColor == "#7A4FD8")
        #expect(followers().map(\.id) == [group])
        #expect(try followed(group, in: target).dismissed.isEmpty)
        #expect(target.selectedTabId == (try view(of: opened.members[0], on: opened.host).id))
        #expect(try await saved.controller.listings().map(\.id) == [group])
        #expect(saved.controller.saver.groupsInProgress.isEmpty)
        // Once more, it only selects the group.
        #expect(try await openGroup(opened) == opening)
        #expect(followers().count == 1)
        if needsAWindow { laptop.windows.close(target) }
        await tearDown(opened.host)
    }

    /// The user also clicked Open Group while the group was still being saved.
    @Test func openGroupWaitsForTheCopyThatIsBeingWritten() async throws {
        let opened = try await shareThree()
        let window = try LaptopWindow()
        let group = try await follow(opened, in: window)
        var opening: Task<RemoteMacGroupOpening, any Error>?
        saved.whileLoadingIndexes = {
            opening = Task { try await openGroup(opened) }
            for _ in 0..<200 { await Task.yield() }
        }
        try await closeIntoCopy(group, of: window)
        #expect(try await opening?.value == RemoteMacGroupOpening(groupID: group, failed: []))
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(followers().map(\.id) == [group])
        window.close()
        await tearDown(opened.host)
    }

    /// The copy is open by then, and its placeholders wait for the host like any others.
    @Test func openGroupEndsWellIfTheHostGoesAwayAfterTheCopyOpened() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        manager.selectWorkspace(shared.workspace)
        saved.whilePersisting = { laptop.hosts.disconnect(opened.id) }

        #expect(try await openGroup(opened) == RemoteMacGroupOpening(groupID: group, failed: []))
        #expect(laptop.entry(opened.id)?.phase != .connected)
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(manager.selectedTabId == manager.workspaceGroupAnchor(for: group)?.id)
        try await change(opened, .away) { _ = try addToHostGroup("shop", opened) }
        #expect(titles(in: group) == ["Website", "docs", "blog", "shop"])
        await tearDown(opened.host)
    }

    @Test func openGroupSaysThatTheCopyDoesNotFit() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        var copy = try await saved.copy(group)
        for _ in 0..<SessionPersistencePolicy.maxWorkspacesPerWindow {
            var more = copy.snapshot.tabManager.workspaces[0]
            more.stableId = UUID()
            more.workspaceId = UUID()
            copy.snapshot.tabManager.workspaces.append(more)
        }
        try await saved.store.save(copy)
        let before = manager.tabs.map(\.id)
        let model = RemoteMacConnectModel(hosts: laptop.hosts)
        await model.openGroup(opened.group.uuidString, on: opened.id)
        #expect(model.notices.map(\.text) == [
            "The window can't hold any more workspaces. The limit is 128. Close some of them, then open Website again.",
        ])
        #expect(manager.tabs.map(\.id) == before)
        #expect(followers().isEmpty)
        await tearDown(opened.host)
    }

    /// The newest copy can't be read. The next one can.
    @Test func openGroupPassesOverADamagedCopy() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        let damaged = try await duplicateCopy(of: group)
        try Data("{".utf8).write(to: saved.file(damaged))
        #expect(try await saved.controller.listings().map(\.id) == [damaged, group])

        #expect(try await openGroup(opened).groupID == group)
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(try Data(contentsOf: saved.file(damaged)) == Data("{".utf8))
        await tearDown(opened.host)
    }

    enum Damage: CaseIterable, Sendable { case damaged, newerFormat, otherGroup }

    @Test(arguments: Damage.allCases)
    func openGroupLeavesACopyThatCannotBeRead(_ damage: Damage) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        let file = saved.file(group)
        var text = try String(contentsOf: file, encoding: .utf8)
        switch damage {
        case .damaged: text = String(text.prefix(text.count / 2))
        case .newerFormat: text = text.replacingOccurrences(of: "\"formatVersion\":1", with: "\"formatVersion\":2")
        case .otherGroup: text = text.replacingOccurrences(of: group.uuidString, with: UUID().uuidString)
        }
        try Data(text.utf8).write(to: file)

        let new = try #require(try await openGroup(opened).groupID)
        #expect(new != group)
        #expect(titles(in: new) == ["Website", "docs", "blog"])
        #expect(followers().map(\.id) == [new])
        _ = try await saved.controller.save(groupId: new, in: manager)
        await saved.save()
        #expect(try Data(contentsOf: file) == Data(text.utf8))
        #expect(try await saved.controller.listings().count == 2)
        await tearDown(opened.host)
    }

    /// The group was ungrouped, so its copy has only workspaces that are still open. There is nothing to bring
    /// back, and the open ones make a new group.
    @Test func openGroupAfterUngroupUsesTheOpenWorkspaces() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.save(groupId: group, in: manager)
        manager.ungroupWorkspaceGroup(groupId: group)
        let before = manager.tabs.map(\.id)

        let new = try #require(try await openGroup(opened).groupID)
        #expect(titles(in: new) == ["Website", "docs", "blog"])
        #expect(manager.tabs.map(\.id) == before)
        #expect(followers().map(\.id) == [new])
        await tearDown(opened.host)
    }

    @Test func openGroupSaysThatTheCopyIsBusy() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        saved.controller.saver.groupsInProgress = [group]
        let model = RemoteMacConnectModel(hosts: laptop.hosts)
        model.onOpened = { Issue.record("It isn't open") }
        await model.openGroup(opened.group.uuidString, on: opened.id)
        #expect(model.notices.map(\.text) == [SavedWorkspaceGroupMessage.inProgressText])
        #expect(followers().isEmpty)
        #expect(laptop.panes(of: opened.host).isEmpty)
        saved.controller.saver.groupsInProgress = []
        await tearDown(opened.host)
    }

    // MARK: One follower

    enum Second: CaseIterable, Sendable { case sameWindow, otherWindow, together }

    /// Copies the saved group, as if there were two that follow the same host group.
    private func duplicateCopy(of group: UUID) async throws -> UUID {
        let copy = try await saved.copy(group), id = UUID()
        var snapshot = copy.snapshot
        snapshot.tabManager.workspaceGroups?[0].id = id
        for index in snapshot.tabManager.workspaces.indices {
            snapshot.tabManager.workspaces[index].groupId = id
            snapshot.tabManager.workspaces[index].stableId = UUID()
            snapshot.tabManager.workspaces[index].workspaceId = UUID()
        }
        snapshot.tabManager.workspaceGroups?[0].anchorWorkspaceId = snapshot.tabManager.workspaces[0].workspaceId
        try await saved.store.save(SavedSidebarGroup(
            id: id, name: copy.name, workspaceCount: copy.workspaceCount, savedAt: copy.savedAt,
            closedItsWindow: false, snapshot: snapshot
        ))
        return id
    }

    @Test(arguments: Second.allCases)
    func onlyOneGroupFollows(_ second: Second) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        let other = try await duplicateCopy(of: group)
        let window = try LaptopWindow()
        switch second {
        case .sameWindow:
            try await openCopy(group)
            try await openCopy(other)
        case .otherWindow:
            try await openCopy(group)
            try await openCopy(other, in: window.manager)
        case .together:
            _ = try await saved.controller.open(ids: [group, other], destination: .window(manager), activate: false)
        }
        let target = second == .otherWindow ? window.manager : manager
        #expect(followers().map(\.id) == [group])
        #expect(target.workspaceGroups.contains { $0.id == other && $0.follows == nil })
        #expect(target.tabs.filter { $0.groupId == other }.map(\.customTitle) == ["Website", "docs", "blog"])
        // Opening changes no copy.
        #expect(try await saved.copy(other).snapshot.followedGroup != nil)

        try await change(opened) {
            manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop")
            _ = try addToHostGroup("shop", opened)
        }
        #expect(titles(in: group) == ["Website", "docs", "blog", "shop"])
        #expect(target.workspaceGroups.first { $0.id == other }?.name == "Website")
        #expect(target.tabs.count { $0.groupId == other } == 3)
        // The + of an ordinary group makes a local workspace.
        #expect(AppDelegate.shared?.hostWorkspaceStarter(inFollowedGroup: group, of: manager) != nil)
        #expect(AppDelegate.shared?.hostWorkspaceStarter(inFollowedGroup: other, of: target) == nil)
        window.close()
        await tearDown(opened.host)
    }

    /// Open Group has no local group before its first workspace is there. Someone opens the copy by hand meanwhile.
    @Test func aCopyThatOpensDuringOpenGroupIsAnOrdinaryGroup() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.close(groupId: group, in: manager, approval: .none)
        // Open Group doesn't know of this one, because its file comes later.
        let copy = try await saved.copy(group)
        try await saved.controller.delete(id: group)
        let (started, start) = AsyncStream<Task<SavedWorkspaceGroupOpenResult, any Error>>.makeStream()
        hook.whileOpening(opened.members[0]) {
            try? await saved.store.save(copy)
            start.yield(Task { try await openCopy(group) })
            for _ in 0..<200 { await Task.yield() }
        }
        let new = try #require(try await openGroup(opened).groupID)
        var opening = started.makeAsyncIterator()
        #expect(try await opening.next()?.value.openedGroupIds == [group])
        await finishPasses(opened.id)
        #expect(followers().map(\.id) == [new])
        #expect(try localGroup(group).follows == nil)
        #expect(titles(in: new) == ["Website", "docs", "blog"])
        await tearDown(opened.host)
    }

    /// A window with the group comes back at that moment. Restoring a window waits for nothing.
    @Test func openGroupUsesAGroupThatAppearsMeanwhile() async throws {
        let opened = try await shareThree()
        let window = try LaptopWindow()
        let group = try await follow(opened, in: window)
        let session = window.manager.sessionSnapshot(includeScrollback: false)
        window.close()
        let again = try LaptopWindow()
        hook.whileOpening(opened.members[0]) { again.manager.restoreSessionSnapshot(session) }
        #expect(try await openGroup(opened).groupID == group)
        await finishPasses(opened.id)
        #expect(followers().map(\.id) == [group])
        #expect(titles(in: group, of: again) == ["Website", "docs", "blog"])
        again.close()
        await tearDown(opened.host)
    }

    enum EarlierRoute: Sendable { case recentlyClosed, previousLaunch, importedFile }

    /// The app brings back a window from before. Its group follows again only if no other one does, and never
    /// because a file says so.
    @Test(.cleansRecentlyClosed, arguments: [
        (EarlierRoute.recentlyClosed, true), (.previousLaunch, true), (.previousLaunch, false), (.importedFile, false),
    ])
    func anEarlierWindowComesBack(_ route: EarlierRoute, isFollowed: Bool) async throws {
        let app = try #require(AppDelegate.shared)
        let opened = try await shareThree()
        let window = try LaptopWindow()
        let group = try await follow(opened, in: window)
        var session = saved.session()
        session.windows = [saved.window(window.manager)]
        session.windows[0].windowId = .ofWindowInEverySession()
        window.close()
        let new = isFollowed ? try await openGroup(opened).groupID : nil
        let windowsBefore = Set(app.mainWindowContexts.values.map(\.windowId))

        switch route {
        case .recentlyClosed:
            ClosedItemHistoryStore.shared.push(.window(ClosedWindowHistoryEntry(snapshot: session.windows[0])))
            #expect(app.reopenMostRecentlyClosedItem(preferredTabManager: manager, shouldActivate: false))
        case .previousLaunch:
            #expect(app.restorePreviousSessionSnapshot(session, shouldActivate: false))
        case .importedFile:
            let file = saved.folder.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).json")
            try JSONEncoder().encode(session).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            guard case .restored = TerminalController.shared.controlSessionImport(source: .file(path: file.path)) else {
                Issue.record("The file was not imported")
                break
            }
        }
        await finishPasses(opened.id)

        let restored = try #require(app.liveManagers().first { $0.workspaceGroups.contains { $0.id == group } })
        #expect(restored.tabs.count { $0.groupId == group } == 3)
        let expected = isFollowed ? new.map { [$0] } ?? [] : route == .importedFile ? [] : [group]
        #expect(followers().map(\.id) == expected)
        #expect(followers().allSatisfy { $0.follows?.dismissed.isEmpty == true })
        for id in app.mainWindowContexts.values.map(\.windowId) where !windowsBefore.contains(id) {
            _ = app.closeMainWindow(windowId: id, recordHistory: false)
        }
        await tearDown(opened.host)
    }

    /// Both hosts are busy. Nothing opens before both are done, and another one that needs both can't block it.
    @Test func copiesOfTwoMacsWaitForBoth() async throws {
        let opened = try await shareThree()
        let mini = makeHost(name: "Mini")
        await mini.listen()
        let miniID = try await laptop.addPairing(with: mini, at: "mini.local")
        await laptop.connect(miniID)
        await waitForGroup(opened.group, of: opened.members, on: mini)
        let groups = [
            try #require(try await openGroup(opened).groupID), try #require(try await openGroup(opened, on: miniID).groupID),
        ]
        for group in groups { _ = try await saved.controller.close(groupId: group, in: manager, approval: .none) }

        let turns = laptop.hosts.follower.turns
        var releases: [AsyncStream<Void>.Continuation] = []
        // The turns are taken in this order, so the second one still holds everything up after the first is over.
        for id in [opened.id, miniID].sorted(by: { $0.hex < $1.hex }) {
            let (gate, release) = AsyncStream<Void>.makeStream()
            releases.append(release)
            turns.add(for: id) { for await _ in gate {} }
        }
        let opening = Task {
            try await saved.controller.open(ids: groups, destination: .window(manager), activate: false)
        }
        let other = Task { try await laptop.hosts.inTurn(ofHosts: [miniID.hex, opened.id.hex]) { followers().count } }
        for release in releases {
            // The copies are read from disk first, which the listing waits for too.
            _ = try await saved.controller.listings()
            for _ in 0..<200 { await Task.yield() }
            #expect(followers().isEmpty)
            release.finish()
        }
        #expect(try await opening.value.openedGroupIds == groups)
        #expect([0, 2].contains(try await other.value))
        #expect(Set(followers().map(\.id)) == Set(groups))
        await tearDown(opened.host, mini)
    }

    // MARK: Delete Group

    private func note(_ workspaces: [Workspace]) -> String? {
        RemoteMacGroupDeletionNote(workspaces: workspaces, catalog: laptop.catalog).text
    }

    @Test func deleteGroupSaysThatTheWorkGoesOn() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        _ = try await saved.controller.save(groupId: group, in: manager)
        let before = tabs(of: opened), requests = opened.host.requests.all.count
        let prompts = Prompts()
        await SavedWorkspaceGroupDeleteFlow(controller: saved.controller, prompts: prompts).run(
            confirmation: try #require(manager.workspaceGrouping.deletionConfirmation(groupId: group)),
            in: manager, window: nil
        )?.value

        #expect(prompts.notes == ["The remote workspaces keep running on Studio."])
        #expect(!manager.workspaceGroups.contains { $0.id == group })
        #expect(laptop.panes(of: opened.host).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: saved.file(group).path))
        await catchUp(opened)
        await laptop.provider(opened.host)?.layoutSync.waitForIdle()
        #expect(tabs(of: opened) == before)
        #expect(titles(in: opened.group) == ["Website", "docs", "blog"])
        #expect(Set(opened.host.requests.all.dropFirst(requests).map(\.method)).isDisjoint(with: Self.changingRequests))

        // With its copy gone, the next Open Group makes a new one.
        #expect(try await openGroup(opened).groupID != group)
        await tearDown(opened.host)
    }

    /// Only work that goes on elsewhere counts, and every Mac that has some is named.
    @Test func theNoteNamesTheMacsWithWork() async throws {
        let opened = try await shareThree()
        let mini = makeHost(name: "Mini")
        await mini.listen()
        let miniID = try await laptop.addPairing(with: mini, at: "mini.local")
        await laptop.connect(miniID)
        await waitForGroup(opened.group, of: opened.members, on: mini)
        try await open(opened.members[0], of: opened)
        try await open(opened.members[1], of: opened)
        bringToFront(window)
        try await laptop.hosts.open(workspaceID: opened.members[2].id.uuidString, on: miniID, focus: false)
        let website = try view(of: opened.members[0], on: opened.host)
        let docs = try view(of: opened.members[1], on: opened.host)
        let blog = try view(of: opened.members[2], on: mini)

        #expect(note([shared.workspace]) == nil)
        #expect(note([]) == nil)
        #expect(note([shared.workspace, website, docs]) == "The remote workspaces keep running on Studio.")
        #expect(note([website, blog]) == "The remote workspaces keep running on Studio and Mini.")
        #expect(note([blog]) == "The remote workspaces keep running on Mini.")

        // The name is known while the Mac is away.
        laptop.hosts.disconnect(opened.id)
        #expect(note([website]) == "The remote workspaces keep running on Studio.")
        await laptop.connect(opened.id)

        // The host has closed this one. Its view stays, because it is in no followed group.
        close(opened.members[0])
        await catchUp(opened)
        #expect(Workspace.liveWorkspace(id: website.id) != nil)
        #expect(note([website]) == nil)
        #expect(note([website, docs]) == "The remote workspaces keep running on Studio.")
        await tearDown(opened.host, mini)
    }
}
