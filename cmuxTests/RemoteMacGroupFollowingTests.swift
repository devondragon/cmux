import AppKit
import CMUXMobileCore
import CmuxCore
import CmuxMobileRPC
import CmuxRemoteMac
import CmuxSurfaceCatalogModel
import CmuxWorkspaces
import Foundation
import Observation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: a group that is open on a laptop follows the host.
extension MobileHostAuthorizationTests.RemoteMacGroupTests {
    /// When the host changes something.
    enum Moment: CaseIterable, Sendable { case connected, away }

    /// How a workspace gets out of the group on the laptop.
    enum Departure: CaseIterable, Sendable { case closed, movedOut, movedToAnotherWindow }

    /// A window that has only what the laptop opened, so that it can be closed and restored.
    @MainActor
    struct LaptopWindow {
        let terminals = TerminalPortalTestWorkspace()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        let manager: TabManager

        init() throws {
            window.isReleasedWhenClosed = false
            terminals.bind(to: window)
            manager = try #require(terminals.workspace.owningTabManager)
        }

        func close() {
            terminals.tearDown()
            window.close()
        }
    }

    // MARK: Helpers

    /// The requests with which a laptop could close or make something on the host.
    static let changingRequests: Set<String> = [
        "workspace.create", "workspace.close", "mobile.terminal.create", "mobile.terminal.close",
        "device.workspace.terminal.create", "device.workspace.layout.apply",
    ]

    /// Changes something on the host, and waits until the laptop has acted on it.
    func change(_ shared: Opened, _ moment: Moment = .connected, _ change: () throws -> Void) async throws {
        if moment == .away { laptop.hosts.disconnect(shared.id) }
        try change()
        if moment == .away { await laptop.connect(shared.id) }
        await catchUp(shared)
    }

    /// Waits until the laptop has the host's list as it is now, and nothing is left to do because of it.
    func catchUp(_ shared: Opened, sourceLocation: SourceLocation = #_sourceLocation) async {
        await laptop.wait(sourceLocation: sourceLocation) { isUpToDate(shared) }
        await finishPasses(shared.id)
    }

    /// Whether the laptop has the host's group and its members as they are now.
    private func isUpToDate(_ shared: Opened) -> Bool {
        guard let link = laptop.provider(shared.host)?.link, link.isConnected, link.terminalList == .current else { return false }
        let records = link.mirror.workspaces.orderedRecords
        let group = manager.workspaceGroups.first { $0.id == shared.group }
        let listed = link.mirror.groups.orderedRecords.first { $0.id == shared.group.uuidString }
        guard listed?.name == group?.name, listed?.anchorWorkspaceID == group?.liveAnchorWorkspaceId?.uuidString,
              records.filter({ $0.groupID == shared.group.uuidString }).map(\.id)
                  == manager.tabs.filter({ $0.groupId == shared.group }).map(\.id.uuidString) else { return false }
        return shared.members.allSatisfy { member in
            let record = records.first { $0.id == member.id.uuidString }
            guard manager.tabs.contains(where: { $0 === member }) else { return record == nil }
            return record?.title == member.title && record?.groupID == member.groupId?.uuidString
                && record?.terminals.count == member.panels.values.count { $0 is TerminalPanel }
        }
    }

    /// Waits for every pass that is due, also for those that come up meanwhile.
    func finishPasses(_ id: RemoteMacID) async {
        let follower = laptop.hosts.follower
        repeat {
            _ = await follower.turns.add(for: id) {}.result
        } while follower.waitingPasses[id] != nil
    }

    /// Opens the group and lets the laptop catch up with what that changed.
    func follow(_ shared: Opened, in other: LaptopWindow? = nil) async throws -> UUID {
        if let other {
            bringToFront(other.window)
            let opening = try await laptop.hosts.openGroup(shared.group.uuidString, on: shared.id) { _, _ in }
            let group = try #require(opening.groupID)
            #expect(other.manager.workspaceGroups.map(\.id) == [group])
            await finishPasses(shared.id)
            return group
        }
        let group = try #require(try await openGroup(shared).groupID)
        #expect(titles(in: group) == shared.members.map(\.customTitle))
        await finishPasses(shared.id)
        return group
    }

    func followed(_ group: UUID, in other: TabManager? = nil) throws -> FollowedGroup {
        try #require((other ?? manager).workspaceGroups.first { $0.id == group }?.follows)
    }

    func titles(in group: UUID, of other: LaptopWindow) -> [String?] {
        other.manager.tabs.filter { $0.groupId == group }.map(\.customTitle)
    }

    func addToHostGroup(_ title: String, _ shared: Opened) throws -> Workspace {
        let new = try addWorkspace(title)
        manager.addWorkspaceToGroup(workspaceId: new.id, groupId: shared.group)
        return new
    }

    /// Puts the focus into a text field, so that a test can tell when something takes it.
    private func focusField() -> NSTextView {
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(field)
        manager.selectWorkspace(shared.workspace)
        #expect(window.makeFirstResponder(field))
        return field
    }

    private func expectUntouched(_ field: NSTextView, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(manager.selectedTabId == shared.id, sourceLocation: sourceLocation)
        #expect(window.firstResponder === field, sourceLocation: sourceLocation)
    }

    /// Starts the laptop over: its windows are saved, close, and come back while the host may have changed.
    func restart(_ windows: [LaptopWindow], meanwhile: () throws -> Void = {}) async throws -> [LaptopWindow] {
        let saved = try windows.map { try JSONEncoder().encode($0.manager.sessionSnapshot(includeScrollback: false)) }
        for window in windows { window.close() }
        laptop.restoreGate = StartupRestoreGate()
        await laptop.restart()
        try meanwhile()
        let restored = try saved.map { data in
            let window = try LaptopWindow()
            window.manager.restoreSessionSnapshot(try JSONDecoder().decode(SessionTabManagerSnapshot.self, from: data))
            return window
        }
        laptop.restoreGate.open()
        return restored
    }

    // MARK: Changes on the host

    @Test(arguments: Moment.allCases)
    func whatJoinsOnTheHostOpensInTheBackground(_ moment: Moment) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let before = tabs(of: opened), field = focusField()
        let loose = try addWorkspace("news")
        try await change(opened, moment) {
            _ = try addToHostGroup("shop", opened)
            manager.addWorkspaceToGroup(workspaceId: loose.id, groupId: opened.group)
        }
        #expect(titles(in: group) == ["Website", "docs", "blog", "shop", "news"])
        expectUntouched(field)
        #expect(tabs(of: opened) == before)
        #expect(loose.panels.count == 1)
        #expect(try followed(group).opened.count == 5)
        #expect(opened.host.requests.methods.isDisjoint(with: Self.changingRequests))
        await tearDown(opened.host)
    }

    @Test(arguments: Moment.allCases)
    func whatLeavesOnTheHostLeavesAndStaysOpen(_ moment: Moment) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let docs = try view(of: opened.members[1], on: opened.host), field = focusField()
        try await change(opened, moment) { manager.removeWorkspaceFromGroup(workspaceId: opened.members[1].id) }
        #expect(titles(in: group) == ["Website", "blog"])
        #expect(try view(of: opened.members[1], on: opened.host) === docs)
        #expect(docs.groupId == nil)
        #expect(try followed(group).opened == [opened.members[0].id.uuidString, opened.members[2].id.uuidString])
        #expect(try followed(group).dismissed.isEmpty)
        expectUntouched(field)

        // It can come back.
        try await change(opened, moment) {
            manager.addWorkspaceToGroup(workspaceId: opened.members[1].id, groupId: opened.group)
        }
        #expect(docs.groupId == group)
        #expect(Set(titles(in: group)) == ["Website", "docs", "blog"])
        #expect(try view(of: opened.members[1], on: opened.host) === docs)
        await tearDown(opened.host)
    }

    @Test(arguments: Moment.allCases)
    func whatClosesOnTheHostCloses(_ moment: Moment) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let field = focusField()
        // Two tabs, which the laptop must not close one by one on the host.
        let source = try #require(opened.members[1].focusedPanelId)
        try await change(opened) {
            _ = try #require(opened.members[1].newTerminalSplit(from: source, orientation: .vertical, focus: false))
        }
        let requests = opened.host.requests.all.count
        try await change(opened, moment) { close(opened.members[1]) }
        #expect(titles(in: group) == ["Website", "blog"])
        #expect(views(of: opened.members[1], on: opened.host).isEmpty)
        #expect(try followed(group).opened == [opened.members[0].id.uuidString, opened.members[2].id.uuidString])
        #expect(try followed(group).dismissed.isEmpty)
        expectUntouched(field)
        #expect(Set(opened.host.requests.all.dropFirst(requests).map(\.method)).isDisjoint(with: Self.changingRequests))
        await tearDown(opened.host)
    }

    @Test(arguments: Moment.allCases)
    func aNewNameAndIconApply(_ moment: Moment) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        try await change(opened, moment) {
            manager.setWorkspaceGroupIcon(groupId: opened.group, symbol: "star.fill")
            manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop")
        }
        #expect(try localGroup(group).name == "Shop")
        #expect(try localGroup(group).iconSymbol == "star.fill")
        #expect(titles(in: group) == ["Website", "docs", "blog"])

        // The user's own ones stay until the host changes the same thing again.
        manager.renameWorkspaceGroup(groupId: group, name: "Mine")
        try await change(opened, moment) { _ = try addToHostGroup("shop", opened) }
        #expect(try localGroup(group).name == "Mine")
        try await change(opened, moment) { manager.renameWorkspaceGroup(groupId: opened.group, name: "Store") }
        #expect(try localGroup(group).name == "Store")
        await tearDown(opened.host)
    }

    @Test(arguments: Moment.allCases)
    func aNewOrderApplies(_ moment: Moment) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let local = try addWorkspace("local")
        manager.addWorkspaceToGroup(workspaceId: local.id, groupId: group)
        let blog = try view(of: opened.members[2], on: opened.host)
        #expect(manager.reorderWorkspace(tabId: local.id, before: blog.id))
        #expect(titles(in: group) == ["Website", "docs", "local", "blog"])
        try await change(opened, moment) {
            #expect(manager.reorderWorkspace(tabId: opened.members[2].id, before: opened.members[1].id))
        }
        #expect(titles(in: opened.group) == ["Website", "blog", "docs"])
        #expect(titles(in: group) == ["Website", "blog", "local", "docs"])
        await tearDown(opened.host)
    }

    @Test(arguments: Moment.allCases)
    func anotherHeaderApplies(_ moment: Moment) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        try await change(opened, moment) {
            manager.setWorkspaceGroupAnchor(groupId: opened.group, workspaceId: opened.members[2].id)
        }
        #expect(try localGroup(group).liveAnchorWorkspaceId == (try view(of: opened.members[2], on: opened.host).id))
        #expect(titles(in: group) == titles(in: opened.group))
        await tearDown(opened.host)
    }

    /// Each Mac has its own.
    @Test(arguments: Moment.allCases)
    func collapsingAndPinningChangeNothing(_ moment: Moment) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let before = try localGroup(group)
        try await change(opened, moment) {
            manager.setWorkspaceGroupCollapsed(groupId: opened.group, isCollapsed: true)
            manager.setWorkspaceGroupPinned(groupId: opened.group, isPinned: true)
        }
        #expect(try localGroup(group) == before)
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        await tearDown(opened.host)
    }

    @Test(arguments: Moment.allCases)
    func anUngroupedGroupStaysAndIsFollowedAgain(_ moment: Moment) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let hostGroup = try localGroup(opened.group), record = try followed(group)
        try await change(opened, moment) { manager.ungroupWorkspaceGroup(groupId: opened.group) }
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(try followed(group) == record)

        // Under the same ID, with one more.
        try await change(opened, moment) {
            manager.workspaceGroups.append(hostGroup)
            for member in opened.members { member.groupId = opened.group }
            _ = try addToHostGroup("shop", opened)
        }
        #expect(titles(in: group) == ["Website", "docs", "blog", "shop"])
        #expect(manager.workspaceGroups.filter { $0.follows != nil }.count == 1)
        await tearDown(opened.host)
    }

    @Test func aDeletedGroupClosesItsViews() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        close(try view(of: opened.members[1], on: opened.host))
        let field = focusField()
        try await change(opened) { manager.deleteWorkspaceGroup(groupId: opened.group, recordHistory: false) }
        #expect(!manager.workspaceGroups.contains { $0.id == group || $0.id == opened.group })
        #expect(manager.tabs.map(\.id) == [self.shared.id])
        expectUntouched(field)
        await tearDown(opened.host)
    }

    /// Without any of its workspaces in the first list, the host may have lost its session. With one, it hasn't.
    @Test(arguments: [true, false])
    func aGroupDeletedWhileAwayClosesOnlyIfTheHostKnowsAWorkspace(isOneLeft: Bool) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        try await change(opened, .away) {
            if isOneLeft { manager.removeWorkspaceFromGroup(workspaceId: opened.members[2].id) }
            manager.deleteWorkspaceGroup(groupId: opened.group, recordHistory: false)
        }
        #expect(titles(in: group) == (isOneLeft ? ["blog"] : ["Website", "docs", "blog"]))
        #expect(try followed(group).opened.count == (isOneLeft ? 1 : 3))
        await tearDown(opened.host)
    }

    @Test func aLocalWorkspaceKeepsAGroupThatWasDeleted() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let local = try addWorkspace("local")
        manager.addWorkspaceToGroup(workspaceId: local.id, groupId: group)
        try await change(opened) { manager.deleteWorkspaceGroup(groupId: opened.group, recordHistory: false) }
        #expect(titles(in: group) == ["local"])
        #expect(try localGroup(group).liveAnchorWorkspaceId == local.id)
        await tearDown(opened.host)
    }

    /// The host reopens it from Recently Closed, so it has the same ID. The user didn't close it here.
    @Test func whatComesBackOnTheHostOpensAgain() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let docs = opened.members[1].id
        try await change(opened) { manager.closeWorkspace(opened.members[1]) }
        #expect(titles(in: group) == ["Website", "blog"])
        try reopenLastClosed(docs)
        await laptop.wait {
            laptop.provider(opened.host)?.link.mirror.workspaces.orderedRecords
                .first { $0.id == docs.uuidString }?.groupID == opened.group.uuidString
        }
        await finishPasses(opened.id)
        #expect(Set(titles(in: group)) == ["Website", "docs", "blog"])
        #expect(titles(in: group) == titles(in: opened.group))
        await tearDown(opened.host)
    }

    /// The host closes it too before a pass has noticed what the user did, and then reopens it. Here that
    /// happens while the host is away. While it is connected, the host's list has the view too in this test,
    /// because both Macs are in one app, so closing the view already causes a pass.
    @Test func whatTheUserClosedStaysClosedWhenTheHostReopensIt() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let docs = opened.members[1].id
        let view = try view(of: opened.members[1], on: opened.host)
        try await change(opened, .away) {
            close(view)
            manager.closeWorkspace(opened.members[1])
        }
        try reopenLastClosed(docs)
        await laptop.wait {
            laptop.provider(opened.host)?.link.mirror.workspaces.orderedRecords
                .first { $0.id == docs.uuidString }.map { $0.groupID == opened.group.uuidString && !$0.terminals.isEmpty } == true
        }
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["Website", "blog"])
        #expect(try followed(group).dismissed == [docs.uuidString])
        await tearDown(opened.host)
    }

    /// A local workspace kept the group while the host's one was gone, and gives the header back.
    @Test func aGroupThatComesBackHasItsHeaderAgain() async throws {
        let opened = try await share([try addWorkspace("Website")])
        let group = try await follow(opened)
        let hostGroup = try localGroup(opened.group), website = opened.members[0].id
        let local = try addWorkspace("local")
        manager.addWorkspaceToGroup(workspaceId: local.id, groupId: group)
        try await change(opened) { manager.closeWorkspace(opened.members[0]) }
        #expect(titles(in: group) == ["local"])
        try reopenLastClosed(website)
        manager.workspaceGroups.append(hostGroup)
        try #require(Workspace.liveWorkspace(id: website)).groupId = opened.group
        await laptop.wait {
            laptop.provider(opened.host)?.link.mirror.groups.orderedRecords.contains { $0.id == opened.group.uuidString } == true
        }
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["Website", "local"])
        #expect(try localGroup(group).liveAnchorWorkspaceId != local.id)
        await tearDown(opened.host)
    }

    private func reopenLastClosed(_ id: UUID) throws {
        #expect(AppDelegate.shared?.reopenMostRecentlyClosedItem(preferredTabManager: manager, shouldActivate: false) == true)
        #expect(Workspace.liveWorkspace(id: id) != nil)
    }

    // MARK: Closed or moved out here

    /// It stays out after a change on the host, a reconnect and a restart, until the user opens it again.
    @Test(arguments: Departure.allCases, Return.allCases)
    func whatTheUserTookOutStaysOut(_ departure: Departure, _ way: Return) async throws {
        let opened = try await shareThree()
        let (website, docs) = (opened.members[0], opened.members[1])
        var windows = [try LaptopWindow()]
        let group = try await follow(opened, in: windows[0])
        let view = try view(of: docs, on: opened.host)
        switch departure {
        case .closed: close(view)
        case .movedOut: windows[0].manager.removeWorkspaceFromGroup(workspaceId: view.id)
        case .movedToAnotherWindow:
            windows.append(try LaptopWindow())
            let id = try #require(AppDelegate.shared?.windowId(for: windows[1].manager))
            #expect(AppDelegate.shared?.moveWorkspaceToWindow(workspaceId: view.id, windowId: id, focus: false) == true)
        }
        func expectOut(sourceLocation: SourceLocation = #_sourceLocation) throws {
            #expect(titles(in: group, of: windows[0]) == ["Website", "blog"], sourceLocation: sourceLocation)
            let views = views(of: docs, on: opened.host)
            #expect(views.count == (departure == .closed ? 0 : 1), sourceLocation: sourceLocation)
            #expect(views.allSatisfy { $0.groupId == nil }, sourceLocation: sourceLocation)
            if departure == .movedToAnotherWindow {
                #expect(views.first?.owningTabManager === windows[1].manager, sourceLocation: sourceLocation)
            }
            #expect(try followed(group, in: windows[0].manager).dismissed == [docs.id.uuidString], sourceLocation: sourceLocation)
        }

        try await change(opened) { manager.setCustomTitle(tabId: docs.id, title: "manual") }
        try expectOut()
        try await change(opened, .away) { manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop") }
        try expectOut()
        windows = try await restart(windows)
        await laptop.wait { laptop.entry(opened.id)?.phase == .connected }
        await catchUp(opened)
        await waitUntilFilled(website, on: opened.host)
        try expectOut()

        bringToFront(windows[0].window)
        switch way {
        case .openGroup:
            let opening = try await laptop.hosts.openGroup(opened.group.uuidString, on: opened.id) { _, _ in }
            #expect(opening == RemoteMacGroupOpening(groupID: group, failed: []))
        case .open: try await laptop.hosts.open(workspaceID: docs.id.uuidString, on: opened.id, focus: false)
        }
        await finishPasses(opened.id)
        // One that is still open is only selected by Open. In another window, it stays there.
        let isBack = departure == .closed || departure == .movedOut && way == .openGroup
        if isBack {
            #expect(titles(in: group, of: windows[0]).count == 3)
            #expect(try followed(group, in: windows[0].manager).dismissed.isEmpty)
            #expect(try self.view(of: docs, on: opened.host).groupId == group)
        } else {
            try expectOut()
        }
        for window in windows { window.close() }
        await tearDown(opened.host)
    }

    func waitUntilFilled(_ member: Workspace, on host: RemoteMacTestHost) async {
        await laptop.wait {
            views(of: member, on: host).contains { view in
                view.panels.values.contains { ($0 as? TerminalPanel)?.deviceAttachment?.isConnected == true }
            }
        }
    }

    // MARK: After a restart

    /// Placeholders come first. What the host did in the meantime applies once it is connected.
    @Test func aRestartedLaptopCatchesUp() async throws {
        let opened = try await shareThree()
        var window = try LaptopWindow()
        let group = try await follow(opened, in: window)
        let requests = opened.host.requests.all.count
        window = try await restart([window]) {
            close(opened.members[1])
            _ = try addToHostGroup("shop", opened)
            manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop")
            // Nothing is decided before all windows are back.
            #expect(laptop.hosts.follower.turns.isIdle)
        }[0]
        // Everything is there before the host is.
        #expect(laptop.panes(of: opened.host).isEmpty)
        #expect(titles(in: group, of: window) == ["Website", "docs", "blog"])
        #expect(window.manager.hostViews(of: laptop.machine(opened.host), in: laptop.catalog).count == 3)

        await laptop.wait { laptop.entry(opened.id)?.phase == .connected }
        await catchUp(opened)
        #expect(titles(in: group, of: window) == ["Website", "blog", "shop"])
        #expect(window.manager.workspaceGroups.first?.name == "Shop")
        await waitUntilFilled(opened.members[0], on: opened.host)
        await waitUntilFilled(opened.members[2], on: opened.host)
        let methods = Set(opened.host.requests.all.dropFirst(requests).map(\.method))
        #expect(methods.isDisjoint(with: Self.changingRequests))
        window.close()
        await tearDown(opened.host)
    }

    /// The host is connected before the second window is back. What is open there must not open again.
    @Test func noPassRunsBeforeEveryWindowIsBack() async throws {
        let opened = try await shareThree()
        let shop = try addWorkspace("shop")
        let first = try LaptopWindow(), second = try LaptopWindow()
        let group = try await follow(opened, in: first)
        try await open(shop, of: opened)
        let secondID = try #require(AppDelegate.shared?.windowId(for: second.manager))
        #expect(AppDelegate.shared?.moveWorkspaceToWindow(
            workspaceId: try view(of: shop, on: opened.host).id, windowId: secondID, focus: false
        ) == true)
        await finishPasses(opened.id)
        #expect(try view(of: shop, on: opened.host).owningTabManager === second.manager)

        let saved = [first, second].map { $0.manager.sessionSnapshot(includeScrollback: false) }
        first.close()
        second.close()
        laptop.restoreGate = StartupRestoreGate()
        await laptop.restart()
        manager.addWorkspaceToGroup(workspaceId: shop.id, groupId: opened.group)
        let one = try LaptopWindow()
        one.manager.restoreSessionSnapshot(saved[0])
        await laptop.wait { isUpToDate(opened) && laptop.panes(of: opened.host).count == 3 }
        #expect(laptop.hosts.follower.waitingPasses[opened.id] != nil)
        #expect(titles(in: group, of: one) == ["Website", "docs", "blog"])
        #expect(views(of: shop, on: opened.host).isEmpty)

        let two = try LaptopWindow()
        two.manager.restoreSessionSnapshot(saved[1])
        laptop.restoreGate.open()
        await finishPasses(opened.id)
        #expect(titles(in: group, of: one) == ["Website", "docs", "blog"])
        #expect(try view(of: shop, on: opened.host).owningTabManager === two.manager)
        one.close()
        two.close()
        await tearDown(opened.host)
    }

    /// As with Reopen for a window in Recently Closed. The host is connected all the time and sends nothing new
    /// afterward, so only the restore itself can start a pass.
    @Test func aWindowThatComesBackCatchesUp() async throws {
        let opened = try await shareThree()
        let window = try LaptopWindow()
        let group = try await follow(opened, in: window)
        let saved = window.manager.sessionSnapshot(includeScrollback: false)
        window.close()
        try await change(opened) {
            close(opened.members[1])
            _ = try addToHostGroup("shop", opened)
        }
        #expect(laptop.panes(of: opened.host).isEmpty)

        let restored = try LaptopWindow()
        restored.manager.restoreSessionSnapshot(saved)
        #expect(laptop.hosts.follower.waitingPasses[opened.id] != nil)
        await finishPasses(opened.id)
        #expect(titles(in: group, of: restored) == ["Website", "blog", "shop"])
        restored.close()
        await tearDown(opened.host)
    }

    // MARK: What the user added

    /// When the host closes a workspace.
    enum Closing: CaseIterable, Sendable { case connected, away, duringARestart }

    /// The host closes a workspace whose view here has a shell of this Mac, next to it or in the Dock.
    @Test(arguments: [false, true], Closing.allCases)
    func theUsersTabsStay(isInDock: Bool, _ closing: Closing) async throws {
        let opened = try await shareThree()
        var window = try LaptopWindow()
        let group = try await follow(opened, in: window)
        var docs = try view(of: opened.members[1], on: opened.host)
        let mirrored = try #require(docs.focusedPanelId)
        var local: UUID
        if isInDock {
            let dock = docs.requiredDockSplitForTesting
            let pane = try #require(dock.bonsplitController.allPaneIds.first)
            local = try #require(dock.newSurface(kind: .terminal, inPane: pane, workingDirectory: "/tmp", focus: false))
        } else {
            // Dragged over from another workspace. A new tab in a view would be the host's.
            let own = try addWorkspace("own"), source = try #require(own.focusedPanelId)
            let shell = try #require(own.newTerminalSplit(from: source, orientation: .vertical, focus: false))
            let moved = try #require(own.detachSurface(panelId: shell.id))
            let pane = try #require(docs.paneId(forPanelId: mirrored))
            local = try #require(docs.attachDetachedSurface(moved, inPane: pane, focus: false))
        }
        switch closing {
        case .connected: try await change(opened) { close(opened.members[1]) }
        case .away: try await change(opened, .away) { close(opened.members[1]) }
        case .duringARestart:
            window = try await restart([window]) { close(opened.members[1]) }[0]
            docs = try #require(window.manager.tabs.first { $0.groupId == group && $0.customTitle == "docs" })
            // The tabs came back under new IDs.
            let waiting = Set(laptop.catalog.pendingRestoredProjections.projections.map(\.panelID))
            let panels = isInDock ? Array(docs.requiredDockSplitForTesting.panels.keys) : Array(docs.panels.keys)
            local = try #require(panels.first { !waiting.contains($0) })
            #expect(docs.panels.count == (isInDock ? 1 : 2))
            await laptop.wait { laptop.entry(opened.id)?.phase == .connected }
            await catchUp(opened)
        }
        #expect(Workspace.liveWorkspace(id: docs.id) === docs)
        #expect(docs.panels[mirrored] == nil)
        #expect((isInDock ? docs.requiredDockSplitForTesting.panels[local] : docs.panels[local]) != nil)
        #expect(docs.panels.count == 1)
        #expect(titles(in: group, of: window).count == 3)
        #expect(!window.manager.hostViews(of: laptop.machine(opened.host), in: laptop.catalog).contains { $0.workspace === docs })
        #expect(try followed(group, in: window.manager).opened.count == 2)
        #expect(try followed(group, in: window.manager).dismissed.isEmpty)
        window.close()
        await tearDown(opened.host)
    }

    /// The terminal of a pane that waited for the host is there, but whoever asked for it isn't done. The pane
    /// is then known in two places.
    @Test func aPaneThatIsKnownTwiceDoesNotTakeAShellAlong() async throws {
        let opened = try await shareThree()
        let docs = opened.members[1], mixed = try addWorkspace("mixed")
        let shell = try #require(mixed.focusedPanelId), machine = laptop.machine(opened.host)
        let reserved = try #require(mixed.reserveCloudTerminalPane(
            machine: machine, at: .workspace(id: mixed.id, placement: .split), focus: false
        ))
        laptop.catalog.record(SurfaceProjection(
            resource: SurfaceResourceID(
                machine: machine, kind: .terminal, key: try #require(docs.focusedPanelId).uuidString
            ),
            workspaceID: mixed.id, panelID: reserved.panelID, remoteWorkspaceID: docs.id.uuidString
        ))
        #expect(mixed.cloudPendingCreations[reserved.panelID] != nil)
        #expect(mixed.panels.count == 2)

        RemoteMacPaneCloser(catalog: laptop.catalog, machine: machine).close(docs.id.uuidString, in: mixed)
        #expect(Workspace.liveWorkspace(id: mixed.id) === mixed)
        #expect(Set(mixed.panels.keys) == [shell])
        await tearDown(opened.host)
    }

    @Test func aWindowWithNothingElseCloses() async throws {
        let opened = try await share([try addWorkspace("Website")])
        let window = try LaptopWindow()
        let first = window.terminals.workspace
        _ = try await follow(opened, in: window)
        window.manager.closeWorkspace(first, recordHistory: false)
        #expect(window.manager.tabs.count == 1)
        try await change(opened) { close(opened.members[0]) }
        #expect(!window.window.isVisible)
        #expect(window.manager.tabs.isEmpty)
        #expect(self.shared.workspace.panels.count == 1)
        window.close()
        await tearDown(opened.host)
    }

    /// The window's Dock closes with the window.
    @Test func aWindowWithTabsInItsDockStays() async throws {
        let opened = try await share([try addWorkspace("Website")])
        let window = try LaptopWindow()
        let first = window.terminals.workspace
        _ = try await follow(opened, in: window)
        window.manager.closeWorkspace(first, recordHistory: false)
        let app = try #require(AppDelegate.shared), id = try #require(app.windowId(for: window.manager))
        let dock = app.windowDock(forWindowId: id)
        let pane = try #require(dock.bonsplitController.allPaneIds.first)
        let local = try #require(dock.newSurface(kind: .terminal, inPane: pane, workingDirectory: "/tmp", focus: false))
        try await change(opened) { close(opened.members[0]) }
        #expect(dock.panels[local] != nil)
        #expect(window.manager.tabs.count == 1)
        #expect(views(of: opened.members[0], on: opened.host).isEmpty)
        dock.closeAllPanels()
        window.close()
        await tearDown(opened.host)
    }

    @Test func aPinnedViewClosesToo() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        manager.setPinned(try view(of: opened.members[1], on: opened.host), pinned: true)
        try await change(opened) { close(opened.members[1]) }
        #expect(titles(in: group) == ["Website", "blog"])
        #expect(views(of: opened.members[1], on: opened.host).isEmpty)
        await tearDown(opened.host)
    }

    // MARK: The header

    @Test(arguments: Moment.allCases)
    func theHostsHeaderLeaves(_ moment: Moment) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        try await change(opened, moment) {
            manager.setWorkspaceGroupAnchor(groupId: opened.group, workspaceId: opened.members[1].id)
            manager.removeWorkspaceFromGroup(workspaceId: opened.members[0].id)
        }
        #expect(titles(in: group) == ["docs", "blog"])
        #expect(try localGroup(group).liveAnchorWorkspaceId == (try view(of: opened.members[1], on: opened.host).id))
        #expect(try view(of: opened.members[0], on: opened.host).groupId == nil)
        await tearDown(opened.host)
    }

    @Test(arguments: [Departure.movedOut, .movedToAnotherWindow])
    func theUserTakesTheHeaderOut(_ departure: Departure) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let header = try view(of: opened.members[0], on: opened.host)
        var other: (TerminalPortalTestWorkspace, NSWindow)?
        if departure == .movedOut {
            manager.removeWorkspaceFromGroup(workspaceId: header.id)
        } else {
            other = try moveToAnotherWindow(header)
        }
        let next = try view(of: opened.members[1], on: opened.host)
        #expect(titles(in: group) == ["docs", "blog"])
        #expect(try localGroup(group).liveAnchorWorkspaceId == next.id)

        // The host still has the old one, which changes nothing here.
        try await change(opened) { _ = try addToHostGroup("shop", opened) }
        #expect(titles(in: group) == ["docs", "blog", "shop"])
        #expect(try localGroup(group).liveAnchorWorkspaceId == next.id)
        #expect(header.groupId == nil)
        if let other {
            close(header)
            other.0.tearDown()
            other.1.close()
        }
        await tearDown(opened.host)
    }

    /// Any other group still ends when its header is taken out.
    @Test func anOrdinaryGroupEndsWithoutItsHeader() async throws {
        let members = try ["a", "b"].map { try addWorkspace($0) }
        let group = try #require(manager.createWorkspaceGroup(name: "Mine", childWorkspaceIds: members.map(\.id), selectAnchor: false))
        manager.removeWorkspaceFromGroup(workspaceId: members[0].id)
        #expect(!manager.workspaceGroups.contains { $0.id == group })
        await tearDown()
    }

    /// The group goes on with the new ones. If the old ones closed first, it would end.
    @Test(arguments: Moment.allCases)
    func aGroupWhoseWorkspacesAreAllReplacedGoesOn(_ moment: Moment) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        var new: [Workspace] = []
        try await change(opened, moment) {
            new = try ["shop", "news"].map { try addToHostGroup($0, opened) }
            manager.setWorkspaceGroupAnchor(groupId: opened.group, workspaceId: new[0].id)
            for member in opened.members { close(member) }
        }
        #expect(titles(in: group) == ["shop", "news"])
        #expect(try followed(group).opened == Set(new.map(\.id.uuidString)))
        let header = try view(of: new[0], on: opened.host)
        #expect(try localGroup(group).liveAnchorWorkspaceId == header.id)
        #expect(header.groupId == group)
        await tearDown(opened.host)
    }

    /// The last member leaves, so the group ends, and is not followed any more.
    @Test func aGroupEndsWithItsLastWorkspace() async throws {
        let opened = try await share([try addWorkspace("Website"), try addWorkspace("docs")])
        let group = try await follow(opened)
        close(try view(of: opened.members[1], on: opened.host))
        try await change(opened) {
            manager.setWorkspaceGroupAnchor(groupId: opened.group, workspaceId: opened.members[1].id)
            manager.removeWorkspaceFromGroup(workspaceId: opened.members[0].id)
        }
        #expect(!manager.workspaceGroups.contains { $0.id == group })
        #expect(try view(of: opened.members[0], on: opened.host).groupId == nil)
        await tearDown(opened.host)
    }

    /// The host's header was brought back here, but could not open yet.
    @Test func aRecordWithoutAHeaderGetsOne() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let docs = try view(of: opened.members[1], on: opened.host)
        manager.setWorkspaceGroupAnchor(groupId: group, workspaceId: docs.id)
        var record = try followed(group)
        record.header = nil
        manager.setFollowedGroup(groupId: group, record)
        try await change(opened) { manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop") }
        #expect(try localGroup(group).liveAnchorWorkspaceId == (try view(of: opened.members[0], on: opened.host).id))
        #expect(try followed(group).header == opened.members[0].id.uuidString)
        await tearDown(opened.host)
    }

    // MARK: Lists that can't be trusted

    @Test func aHostWithoutItsSessionClosesNothing() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let record = try followed(group)
        laptop.hosts.disconnect(opened.id)
        fault.losesSession.turnOn()
        await laptop.connect(opened.id)
        await laptop.wait { laptop.provider(opened.host)?.link.mirror.workspaces.orderedRecords.map(\.title) == ["folder"] }
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(try followed(group) == record)

        // The same connection, and now the host has everything again, and one more.
        fault.losesSession.turnOff()
        _ = try addToHostGroup("shop", opened)
        await laptop.provider(opened.host)?.link.fetchNow()
        await catchUp(opened)
        #expect(titles(in: group) == ["Website", "docs", "blog", "shop"])
        // From here on, a list without them means that they are closed.
        try await change(opened) { close(opened.members[1]) }
        #expect(titles(in: group) == ["Website", "blog", "shop"])
        await tearDown(opened.host)
    }

    /// The host restarts without its session while the group opens.
    /// Hidden, minimized and full screen windows are the host's all the same. Minimized ones and those of a hidden
    /// app aren't visible either.
    @Test func aHostWithoutAVisibleWindowStillListsItsWork() async throws {
        let opened = try await shareThree()
        let laptopWindow = try LaptopWindow()
        let group = try await follow(opened, in: laptopWindow)
        window.orderOut(nil)
        #expect(!window.isVisible)
        // Something closes, so the laptop asks for the whole list.
        let asked = opened.host.requests.all.count { $0.method == "mobile.sync.fetch" }
        try await change(opened) { close(opened.members[1]) }
        #expect(opened.host.requests.all.count { $0.method == "mobile.sync.fetch" } > asked)
        #expect(titles(in: group, of: laptopWindow) == ["Website", "blog"])
        try await change(opened, .away) { manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop") }
        #expect(titles(in: group, of: laptopWindow) == ["Website", "blog"])
        #expect(try followed(group, in: laptopWindow.manager).name == "Shop")
        laptopWindow.close()
        await tearDown(opened.host)
    }

    @Test func aHostThatLosesItsSessionMeanwhileClosesNothing() async throws {
        let opened = try await shareThree()
        hook.whileOpening(opened.members[1]) {
            laptop.hosts.disconnect(opened.id)
            fault.losesSession.turnOn()
        }
        let opening = try await openGroup(opened)
        await laptop.connect(opened.id)
        await laptop.wait { laptop.provider(opened.host)?.link.mirror.workspaces.orderedRecords.map(\.title) == ["folder"] }
        await finishPasses(opened.id)
        #expect(titles(in: opening.groupID).first == "Website")
        #expect(try view(of: opened.members[0], on: opened.host).groupId == opening.groupID)
        await tearDown(opened.host)
    }

    /// Changes arrive, but the host doesn't confirm them with a whole list.
    @Test func withoutAWholeListNothingClosesOrLeaves() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        fault.refuses.turnOn()
        try await change(opened) {
            manager.removeWorkspaceFromGroup(workspaceId: opened.members[2].id)
            close(opened.members[1])
        }
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(try followed(group).opened.count == 3)

        fault.refuses.turnOff()
        try await change(opened) { manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop") }
        #expect(titles(in: group) == ["Website"])
        #expect(try view(of: opened.members[2], on: opened.host).groupId == nil)
        await tearDown(opened.host)
    }

    /// The host closes another workspace after it made its list and before the list arrives.
    @Test func aChangeThatOvertakesTheListIsAskedForAgain() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let blog = opened.members[2].id.uuidString
        hook.beforeTheNextListArrives { list in
            close(opened.members[2])
            await laptop.wait {
                laptop.provider(opened.host)?.link.mirror.workspaces.orderedRecords.contains { $0.id == blog } == false
            }
            return list
        }
        try await change(opened) { close(opened.members[1]) }
        #expect(titles(in: group) == ["Website"])
        #expect(try followed(group).opened == [opened.members[0].id.uuidString])
        await tearDown(opened.host)
    }

    /// The list goes further than the host's changes did, and never fits what comes after it.
    @Test func aListThatNeverFitsIsNotAskedForForever() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        hook.beforeTheNextListArrives { list in
            guard let workspaces = list.workspaces else { return list }
            return MobileSyncFetchResponse(
                epoch: list.epoch,
                workspaces: MobileSyncCollectionPayload(
                    mode: workspaces.mode, rev: workspaces.rev + 1_000_000, fromRev: workspaces.fromRev,
                    records: workspaces.records, removedIDs: workspaces.removedIDs
                ),
                groups: nil
            )
        }
        let fetches = opened.host.requests.successes(of: "mobile.sync.fetch")
        try await change(opened) { close(opened.members[1]) }
        #expect((1...3).contains(opened.host.requests.successes(of: "mobile.sync.fetch") - fetches))
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(try followed(group).opened.count == 3)
        await tearDown(opened.host)
    }

    /// When the host ungroups, the workspaces come first and still name a group that is listed.
    @Test func halfAChangeRemovesNothing() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let mirror = try #require(laptop.provider(opened.host)).link.mirror.workspaces
        let members = Set(opened.members.map(\.id.uuidString))
        try pretend(mirror.orderedRecords.filter { members.contains($0.id) }.map { record in
            WorkspaceSyncRecord(
                id: record.id, windowID: record.windowID, title: record.title, currentDirectory: nil,
                isSelected: false, isPinned: false, groupID: nil, preview: nil, previewAt: nil, lastActivityAt: 0,
                hasUnread: false, sortIndex: record.sortIndex, terminals: record.terminals
            )
        }, in: .workspaces, after: mirror.cursor, on: opened.host)
        #expect(laptop.hosts.follower.waitingPasses[opened.id] != nil)
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(try followed(group).opened == members)
        await tearDown(opened.host)
    }

    // MARK: Terminals that end on the host

    /// The view keeps the ended terminal. It never closes by itself, so one that is gone was closed by the user.
    @Test(arguments: [true, false])
    func aViewOutlivesItsTerminals(isReplaced: Bool) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let docs = opened.members[1], view = try view(of: docs, on: opened.host)
        await waitUntilFilled(docs, on: opened.host)
        let terminal = try #require(docs.focusedPanelId), pane = try #require(docs.bonsplitController.allPaneIds.first)
        try await change(opened) {
            if isReplaced {
                _ = try #require(docs.newTerminalSurface(inPane: pane, focus: false))
            } else {
                _ = try #require(docs.newBrowserSurface(inPane: pane, focus: false))
            }
            #expect(docs.closePanel(terminal, force: true))
        }
        await laptop.provider(opened.host)?.layoutSync.waitForIdle()
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(try self.view(of: docs, on: opened.host) === view)
        #expect(try followed(group).opened.count == 3)
        #expect(try followed(group).dismissed.isEmpty)
        if isReplaced {
            let new = try #require(docs.focusedPanelId).uuidString
            await laptop.wait { laptop.panes(of: opened.host).contains { $0.resource.key == new } }
            await laptop.provider(opened.host)?.layoutSync.waitForIdle()
            #expect(view.panels.count == 1)
            #expect(view.groupId == group)
        }
        await tearDown(opened.host)
    }

    /// A workspace that the user closed stays closed, also when it has no terminal for a while.
    @Test func whatTheUserClosedStaysClosedWithoutTerminals() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let docs = opened.members[1]
        close(try view(of: docs, on: opened.host))
        let terminal = try #require(docs.focusedPanelId)
        let pane = try #require(docs.bonsplitController.allPaneIds.first)
        try await change(opened) {
            _ = try #require(docs.newBrowserSurface(inPane: pane, focus: false))
            #expect(docs.closePanel(terminal, force: true))
        }
        try await change(opened) { _ = try #require(docs.newTerminalSurface(inPane: pane, focus: false)) }
        #expect(titles(in: group) == ["Website", "blog"])
        #expect(try followed(group).dismissed == [docs.id.uuidString])
        await tearDown(opened.host)
    }

    // MARK: Several at once

    /// The group that gets the workspace is looked at before the one that has to let it go.
    @Test func aWorkspaceMovesFromOneFollowedGroupToAnother() async throws {
        let opened = try await shareThree()
        let other = try addWorkspace("Shop")
        let hostShop = try #require(manager.createWorkspaceGroup(name: "Shop", childWorkspaceIds: [other.id], selectAnchor: false))
        await laptop.wait {
            laptop.provider(opened.host)?.link.mirror.workspaces.orderedRecords
                .first { $0.id == other.id.uuidString }?.groupID == hostShop.uuidString
        }
        bringToFront(window)
        let shop = try #require(try await laptop.hosts.openGroup(hostShop.uuidString, on: opened.id) { _, _ in }.groupID)
        let website = try await follow(opened)
        #expect(manager.workspaceGroups.compactMap(\.follows?.groupID) == [hostShop.uuidString, opened.group.uuidString])
        let docs = try view(of: opened.members[1], on: opened.host)
        try await change(opened) {
            manager.addWorkspaceToGroup(workspaceId: opened.members[1].id, groupId: hostShop)
        }
        #expect(titles(in: website) == ["Website", "blog"])
        #expect(titles(in: shop) == ["Shop", "docs"])
        #expect(try view(of: opened.members[1], on: opened.host) === docs)
        #expect(try followed(shop).opened.contains(opened.members[1].id.uuidString))
        #expect(try followed(website).dismissed.isEmpty)
        await tearDown(opened.host)
    }

    @Test(arguments: [true, false])
    func everyCopyLeavesOrCloses(closes: Bool) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let docs = opened.members[1]
        // Older versions could open a workspace twice.
        let provider = try #require(laptop.provider(opened.host))
        let workspace = try #require(provider.info.remoteWorkspaces?.first { $0.id == docs.id.uuidString })
        bringToFront(window)
        let copy = try await TerminalController.openExistingRemoteWorkspace(
            workspace, machine: provider.machine, provider: provider, catalog: laptop.catalog, focus: false
        ).workspaceID
        manager.addWorkspaceToGroup(workspaceId: copy, groupId: group)
        #expect(views(of: docs, on: opened.host).filter { $0.groupId == group }.count == 2)
        try await change(opened) {
            if closes { close(docs) } else { manager.removeWorkspaceFromGroup(workspaceId: docs.id) }
        }
        #expect(titles(in: group) == ["Website", "blog"])
        let views = views(of: docs, on: opened.host)
        #expect(views.count == (closes ? 0 : 2))
        #expect(views.allSatisfy { $0.groupId == nil })
        await tearDown(opened.host)
    }

    @Test func aChangeDuringAPassIsPartOfTheNext() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let shop = try addWorkspace("shop")
        hook.whileOpening(shop) {
            close(opened.members[2])
            manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop")
            for view in views(of: opened.members[1], on: opened.host) { close(view) }
        }
        try await change(opened) { manager.addWorkspaceToGroup(workspaceId: shop.id, groupId: opened.group) }
        await catchUp(opened)
        #expect(titles(in: group) == ["Website", "shop"])
        #expect(try localGroup(group).name == "Shop")
        #expect(try followed(group).dismissed == [opened.members[1].id.uuidString])
        await tearDown(opened.host)
    }

    /// A new workspace that can't open is tried again after the next connection.
    @Test func whatDidNotOpenIsTriedAgain() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let shop = try addWorkspace("shop"), count = manager.tabs.count
        hook.whileOpening(shop) { laptop.hosts.disconnect(opened.id) }
        manager.addWorkspaceToGroup(workspaceId: shop.id, groupId: opened.group)
        await laptop.wait { laptop.entry(opened.id)?.phase != .connected }
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(manager.tabs.count == count)
        #expect(try followed(group).dismissed.isEmpty)
        await laptop.connect(opened.id)
        await catchUp(opened)
        #expect(titles(in: group) == ["Website", "docs", "blog", "shop"])
        await tearDown(opened.host)
    }

    // MARK: Endings

    @Test func nothingHereClosesAnythingOnTheHost() async throws {
        let opened = try await shareThree()
        let before = tabs(of: opened), hostTitles = titles(in: opened.group)
        var requests = opened.host.requests.all.count
        func expectHostUnchanged(sourceLocation: SourceLocation = #_sourceLocation) async {
            await catchUp(opened, sourceLocation: sourceLocation)
            await laptop.provider(opened.host)?.layoutSync.waitForIdle()
            #expect(tabs(of: opened) == before, sourceLocation: sourceLocation)
            #expect(titles(in: opened.group) == hostTitles, sourceLocation: sourceLocation)
            let new = Set(opened.host.requests.all.dropFirst(requests).map(\.method))
            #expect(new.isDisjoint(with: Self.changingRequests), sourceLocation: sourceLocation)
            requests = opened.host.requests.all.count
        }

        let group = try await follow(opened)
        for member in opened.members { await waitUntilFilled(member, on: opened.host) }
        close(try view(of: opened.members[1], on: opened.host))
        await expectHostUnchanged()
        manager.deleteWorkspaceGroup(groupId: group)
        #expect(laptop.panes(of: opened.host).isEmpty)
        await expectHostUnchanged()

        let window = try LaptopWindow()
        _ = try await follow(opened, in: window)
        for member in opened.members { await waitUntilFilled(member, on: opened.host) }
        let id = try #require(AppDelegate.shared?.windowId(for: window.manager))
        #expect(AppDelegate.shared?.closeMainWindow(windowId: id, recordHistory: false) == true)
        #expect(laptop.panes(of: opened.host).isEmpty)
        await expectHostUnchanged()
        window.close()
        await tearDown(opened.host)
    }

    /// What the follower uses to close a view, on a workspace that the host still has. The host is connected, and
    /// a tab that the user closes would close there too.
    @Test func closingAViewForTheHostAsksTheHostForNothing() async throws {
        let opened = try await shareThree()
        let docs = opened.members[1], source = try #require(docs.focusedPanelId)
        _ = try #require(docs.newTerminalSplit(from: source, orientation: .vertical, focus: false))
        await catchUp(opened)
        _ = try await follow(opened)
        let view = try view(of: docs, on: opened.host), provider = try #require(laptop.provider(opened.host))
        await laptop.wait { view.panels.values.allSatisfy { ($0 as? TerminalPanel)?.deviceAttachment?.isConnected == true } }
        await provider.layoutSync.waitForIdle()
        #expect(view.panels.count == 2)
        let before = tabs(of: opened), requests = opened.host.requests.all.count

        RemoteMacPaneCloser(catalog: laptop.catalog, machine: provider.machine).close(docs.id.uuidString, in: view)
        #expect(Workspace.liveWorkspace(id: view.id) == nil)
        await provider.layoutSync.waitForIdle()
        await catchUp(opened)
        #expect(tabs(of: opened) == before)
        #expect(Set(opened.host.requests.all.dropFirst(requests).map(\.method)).isDisjoint(with: Self.changingRequests))
        await tearDown(opened.host)
    }

    @Test func removingThePairingHereEndsFollowing() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let local = try addWorkspace("local")
        manager.addWorkspaceToGroup(workspaceId: local.id, groupId: group)
        let before = tabs(of: opened)
        #expect(try await laptop.hosts.remove(opened.id) == .removedOnBoth)
        #expect(titles(in: group) == ["local"])
        #expect(try localGroup(group).follows == nil)
        #expect(laptop.panes(of: opened.host).isEmpty)
        #expect(tabs(of: opened) == before)
        #expect(opened.host.requests.methods.isDisjoint(with: Self.changingRequests))
        await tearDown(opened.host)
    }

    @Test func aRemovalByTheHostKeepsTheGroup() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let record = try followed(group)
        try await opened.host.host.remove(laptop.identity.id)
        _ = await laptop.waitUntilBlocked(opened.id)
        _ = try addToHostGroup("shop", opened)
        await finishPasses(opened.id)
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(try followed(group) == record)

        let code = try await opened.host.host.startPairing()
        _ = try await laptop.hosts.pair(address: "studio.local:\(opened.host.preferences.port)", code: code.display)
        await laptop.wait { laptop.entry(opened.id)?.phase == .connected }
        await catchUp(opened)
        #expect(titles(in: group) == ["Website", "docs", "blog", "shop"])
        await tearDown(opened.host)
    }

    // MARK: Cost

    @Test func withoutAFollowedGroupNothingIsLookedAt() async throws {
        let opened = try await shareThree()
        let provider = try #require(laptop.provider(opened.host)), paired = try #require(laptop.entry(opened.id)).host
        var calls = 0
        let follower = RemoteMacGroupFollower(catalog: laptop.catalog, managers: { [manager] in
            calls += 1
            return [manager]
        })
        var readsWorkspaces = false
        for _ in 0..<3 {
            withObservationTracking {
                follower.listChanged(on: paired, provider: provider)
            } onChange: { MainActor.assumeIsolated { readsWorkspaces = true } }
        }
        // One look at the groups each time, and none at the workspaces.
        #expect(calls == 3)
        #expect(follower.turns.isIdle)
        #expect(follower.waitingPasses.isEmpty)
        #expect(follower.memories.isEmpty)
        _ = try addWorkspace("another")
        #expect(!readsWorkspaces)
        #expect(laptop.hosts.follower.turns.isIdle)

        // Without a list from this connection, not even that.
        laptop.hosts.disconnect(opened.id)
        follower.listChanged(on: paired, provider: provider)
        #expect(calls == 3)
        await tearDown(opened.host)
    }

    /// A host sends changes all the time, such as titles. They don't try again what failed, and ask for no list.
    @Test func aChangeOutsideTheGroupsAsksForNothing() async throws {
        let opened = try await shareThree(), shop = try addWorkspace("shop"), news = try addWorkspace("news")
        await laptop.wait {
            laptop.provider(opened.host)?.link.mirror.workspaces.orderedRecords.contains { $0.id == news.id.uuidString } == true
        }
        let group = try await follow(opened)
        await laptop.provider(opened.host)?.layoutSync.waitForIdle()
        let record = try followed(group), fetches = opened.host.requests.successes(of: "mobile.sync.fetch")
        try await change(opened) { manager.setCustomTitle(tabId: opened.members[1].id, title: "manual") }
        #expect(opened.host.requests.successes(of: "mobile.sync.fetch") == fetches)
        #expect(try followed(group) == record)

        /// Tells the laptop that this workspace is in the group, with one terminal.
        func list(_ workspace: Workspace, as title: String, terminal: String) async throws {
            let mirror = try #require(laptop.provider(opened.host)).link.mirror.workspaces
            let known = try #require(mirror.orderedRecords.first { $0.id == workspace.id.uuidString })
            try pretend([WorkspaceSyncRecord(
                id: known.id, windowID: known.windowID, title: title, currentDirectory: nil, isSelected: false,
                isPinned: false, groupID: opened.group.uuidString, preview: nil, previewAt: nil, lastActivityAt: 0,
                hasUnread: false, sortIndex: known.sortIndex,
                terminals: [WorkspaceSyncRecord.Terminal(
                    id: terminal, title: "zsh", currentDirectory: nil, isReady: true, isFocused: true
                )]
            )], in: .workspaces, after: mirror.cursor, on: opened.host)
            // Not `finishPasses`, which never ends if each attempt causes the next one.
            for _ in 0..<3 { _ = await laptop.hosts.follower.turns.add(for: opened.id) {}.result }
        }
        func attempts() -> Int { hook.layoutRequests.count { $0 == shop.id.uuidString } }
        let tabs = manager.tabs.map(\.id)
        try await list(shop, as: "shop", terminal: "not-a-terminal")
        #expect(attempts() == 1)
        try await list(shop, as: "shop 2", terminal: "not-a-terminal")
        #expect(attempts() == 1)
        #expect(manager.tabs.map(\.id) == tabs)

        // Another one in the group is a reason to try again.
        try await list(shop, as: "shop", terminal: try #require(shop.focusedPanelId).uuidString)
        try await list(news, as: "news", terminal: try #require(news.focusedPanelId).uuidString)
        #expect(titles(in: group) == ["Website", "manual", "blog", "shop", "news"])
        #expect(attempts() == 2)
        await tearDown(opened.host)
    }
}
