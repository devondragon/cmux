import AppKit
import CmuxRemoteMac
import CmuxSurfaceCatalogModel
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: workspaces on the laptop that have tabs of a host's workspace and tabs of this Mac. Some are the view of
/// that workspace, and some are the user's own.
extension MobileHostAuthorizationTests.RemoteMacGroupTests {
    /// How a tab of the host gets into a workspace of the user.
    enum Mixing: CaseIterable, Sendable { case dragged, openedThere }

    /// Where a view with a tab of this Mac was in the meantime.
    enum Detour: CaseIterable, Sendable { case none, restart }

    // MARK: Helpers

    /// Puts a tab of the host's workspace into a workspace of the user, beside the shell there.
    private func put(_ member: Workspace, of opened: Opened, into own: Workspace, _ way: Mixing) async throws {
        let shells = own.panels.count
        switch way {
        case .dragged:
            if views(of: member, on: opened.host).isEmpty { try await open(member, of: opened) }
            let view = try view(of: member, on: opened.host)
            let panel = try #require(view.focusedPanelId), app = try #require(AppDelegate.shared)
            // It was the only tab, so the view closes.
            #expect(app.moveSurface(panelId: panel, toWorkspace: own.id, focus: false, focusWindow: false))
            #expect(Workspace.liveWorkspace(id: view.id) == nil)
            // The catalog doesn't notice that such a tab is in another workspace now, so nothing else can be checked.
        case .openedThere:
            // As "Open All Here" and `vm.workspace_open` with `here` do.
            let machine = laptop.machine(opened.host)
            _ = try await laptop.catalog.projectGroup(
                try laptop.catalog.remoteWorkspaceGroup(machine: machine, workspaceID: member.id.uuidString),
                into: .workspace(id: own.id, placement: .tab), focus: false
            )
            #expect(views(of: member, on: opened.host).contains { $0 === own })
        }
        #expect(own.panels.count == shells + 1)
    }

    /// Drags a shell of this Mac into a view.
    private func addShell(to view: Workspace) throws -> UUID {
        let source = try addWorkspace("source"), first = try #require(source.focusedPanelId)
        let shell = try #require(source.newTerminalSplit(from: first, orientation: .vertical, focus: false))
        let moved = try #require(source.detachSurface(panelId: shell.id))
        let mirrored = try #require(view.focusedPanelId)
        let pane = try #require(view.paneId(forPanelId: mirrored))
        let added = try #require(view.attachDetachedSurface(moved, inPane: pane, focus: false))
        close(source)
        return added
    }

    // MARK: The user's own workspace

    /// One tab isn't the workspace. The full view opens, and the user's workspace stays what it is.
    @Test(arguments: Mixing.allCases, Way.allCases)
    func aWorkspaceWithOneTabOfTheHostIsNoView(_ mixing: Mixing, _ way: Way) async throws {
        let opened = try await shareThree()
        let own = try addWorkspace("own"), docs = opened.members[1]
        let shell = try #require(own.focusedPanelId)
        try await put(docs, of: opened, into: own, mixing)
        let panels = Set(own.panels.keys), before = tabs(of: opened)

        switch way {
        case .openGroup:
            let opening = try await openGroup(opened)
            #expect(opening.failed.isEmpty)
            #expect(titles(in: opening.groupID) == ["Website", "docs", "blog"])
            #expect(try await openGroup(opened) == opening)
            #expect(try localGroup(opening.groupID).follows?.dismissed.isEmpty == true)
        case .open:
            for _ in 0..<2 {
                try await open(docs, of: opened, focus: true)
                let full = try #require(views(of: docs, on: opened.host).first { $0 !== own })
                #expect(manager.selectedTabId == full.id)
                #expect(full.customTitle == "docs")
            }
        }
        #expect(views(of: docs, on: opened.host).filter { $0 !== own }.count == 1)
        #expect(own.groupId == nil)
        #expect(Set(own.panels.keys) == panels)
        #expect(panels.contains(shell))
        #expect(tabs(of: opened) == before)
        #expect(opened.host.requests.methods.isDisjoint(with: Self.changingRequests))
        await tearDown(opened.host)
    }

    /// Such a workspace with tabs of several of the host's workspaces is the view of none of them either.
    @Test func aWorkspaceWithTabsOfTwoOfThemKeepsNoneFromOpening() async throws {
        let opened = try await shareThree()
        let own = try addWorkspace("own")
        for member in opened.members.suffix(2) { try await put(member, of: opened, into: own, .openedThere) }
        let opening = try await openGroup(opened)
        #expect(opening.failed.isEmpty)
        #expect(titles(in: opening.groupID) == ["Website", "docs", "blog"])
        #expect(own.groupId == nil)
        #expect(own.panels.count == 3)
        await tearDown(opened.host)
    }

    /// The catalog guesses a workspace's binding from its terminals and browsers. Beside something else, such as a
    /// file, a tab of the host is the only one that it sees. The guess must not make a view.
    @Test func aTabBesideSomethingThatIsNoTerminalMakesNoView() async throws {
        let opened = try await shareThree()
        let own = try addWorkspace("own", .cloudVMLoading), docs = opened.members[1]
        try await put(docs, of: opened, into: own, .openedThere)
        #expect(own.cloudBindingState.viewedHostWorkspace == nil)
        let opening = try await openGroup(opened)
        // Not by title: with this guess, the catalog also gives the host's workspace the name of the one here.
        #expect(views(of: docs, on: opened.host).filter { $0 !== own }.map(\.groupId) == [opening.groupID])
        #expect(titles(in: opening.groupID).count == 3)
        #expect(own.groupId == nil)
        await tearDown(opened.host)
    }

    /// The user put their workspace into the group. It is neither the host's to take out nor to close.
    @Test(arguments: [true, false])
    func theUsersWorkspaceStaysWhenTheHostTakesItsTabsAway(closes: Bool) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let own = try addWorkspace("own"), docs = opened.members[1]
        let shell = try #require(own.focusedPanelId)
        try await put(docs, of: opened, into: own, .openedThere)
        manager.addWorkspaceToGroup(workspaceId: own.id, groupId: group)
        try await change(opened) {
            if closes { close(docs) } else { manager.removeWorkspaceFromGroup(workspaceId: docs.id) }
        }
        #expect(Set(titles(in: group)) == ["Website", "blog", "own"])
        #expect(own.groupId == group)
        #expect(own.panels[shell] != nil)
        #expect(views(of: docs, on: opened.host).filter { $0 !== own }.count == (closes ? 0 : 1))
        await tearDown(opened.host)
    }

    /// The user dragged the view's only tab away, which closed it. That counts as closing it.
    @Test func aViewWhoseTabWasDraggedAwayStaysClosed() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let own = try addWorkspace("own"), docs = opened.members[1]
        try await put(docs, of: opened, into: own, .dragged)
        try await change(opened) { manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop") }
        #expect(titles(in: group) == ["Website", "blog"])
        #expect(try followed(group).dismissed == [docs.id.uuidString])
        #expect(own.groupId == nil)

        try await openGroup(opened)
        #expect(titles(in: group) == ["Website", "docs", "blog"])
        #expect(own.groupId == nil)
        #expect(own.panels.count == 2)
        await tearDown(opened.host)
    }

    // MARK: Names

    /// How a workspace of the user gets a tab of the host as its only terminal.
    enum Alone: CaseIterable, Sendable { case besideSomethingElse, afterItsShellClosed }

    /// The user named their own workspace, not the host's.
    @Test(arguments: Alone.allCases)
    func aWorkspaceWithATabOfTheHostKeepsItsNameToItself(_ alone: Alone) async throws {
        let opened = try await shareThree(), docs = opened.members[1]
        let own = try addWorkspace("own", alone == .besideSomethingElse ? .cloudVMLoading : .terminal)
        let first = try #require(own.focusedPanelId)
        try await put(docs, of: opened, into: own, .openedThere)
        if alone == .afterItsShellClosed { #expect(own.closePanel(first, force: true)) }
        // Each new tab makes the catalog guess again.
        laptop.catalog.reconcileCloudWorkspaceBinding(localWorkspaceID: own.id)
        await catchUp(opened)
        #expect(docs.customTitle == "docs")

        if alone == .besideSomethingElse {
            #expect(manager.setCustomTitle(tabId: own.id, title: "mine"))
            #expect(own.customTitle == "mine")
            await catchUp(opened)
            #expect(docs.customTitle == "docs")
        }
        #expect(!opened.host.requests.methods.contains("workspace.action"))
        await tearDown(opened.host)
    }

    @Test func renamingAViewRenamesTheHostsWorkspace() async throws {
        let opened = try await shareThree(), docs = opened.members[1]
        try await open(docs, of: opened)
        let view = try view(of: docs, on: opened.host)
        #expect(manager.setCustomTitle(tabId: view.id, title: "api"))
        await laptop.wait { docs.customTitle == "api" && view.customTitle == "api" }

        // One that the host is still making: the user names it before the host has said which one it is.
        let blog = opened.members[2], new = try addWorkspace("notes"), shell = try #require(new.focusedPanelId)
        try await put(blog, of: opened, into: new, .openedThere)
        #expect(new.closePanel(shell, force: true))
        laptop.catalog.bindCloudWorkspace(
            localWorkspaceID: new.id, machine: laptop.machine(opened.host), remoteWorkspaceID: blog.id.uuidString,
            generatedTitle: "blog"
        )
        await laptop.wait { blog.customTitle == "notes" }
        await opened.host.wait { opened.host.requests.successes(of: "workspace.action") == 2 }
        await tearDown(opened.host)
    }

    // MARK: A real view

    /// The opposite mistake would open a workspace twice.
    @Test(arguments: Detour.allCases)
    func aViewWithATabOfThisMacIsStillTheView(_ detour: Detour) async throws {
        let opened = try await shareThree()
        var window = try LaptopWindow()
        bringToFront(window.window)
        let docs = opened.members[1]
        try await laptop.hosts.open(workspaceID: docs.id.uuidString, on: opened.id, focus: false)
        _ = try addShell(to: try view(of: docs, on: opened.host))
        if detour == .restart {
            window = try await restart([window])[0]
            await laptop.wait { laptop.entry(opened.id)?.phase == .connected }
            await catchUp(opened)
            await laptop.wait { !views(of: docs, on: opened.host).isEmpty }
        }
        let full = try view(of: docs, on: opened.host)
        #expect(full.panels.count == 2)

        bringToFront(window.window)
        try await laptop.hosts.open(workspaceID: docs.id.uuidString, on: opened.id, focus: true)
        #expect(window.manager.selectedTabId == full.id)
        let group = try await follow(opened, in: window)
        #expect(titles(in: group, of: window) == ["Website", "docs", "blog"])
        #expect(full.groupId == group)
        #expect(try view(of: docs, on: opened.host) === full)

        // It closes with the host's workspace, except for the user's tab.
        try await change(opened) { close(docs) }
        #expect(views(of: docs, on: opened.host).isEmpty)
        #expect(full.panels.count == 1)
        #expect(full.groupId == group)
        window.close()
        await tearDown(opened.host)
    }

    /// The user made the view: a workspace with nothing but the host's tabs gets all of them. From when it is in the
    /// group, a tab of this Mac changes nothing about it.
    @Test func aViewThatTheUserMadeCanGetATabOfThisMac() async throws {
        let opened = try await shareThree()
        let own = try addWorkspace("own"), docs = opened.members[1]
        let shell = try #require(own.focusedPanelId)
        try await put(docs, of: opened, into: own, .openedThere)
        #expect(own.closePanel(shell, force: true))
        let opening = try await openGroup(opened)
        let group = try #require(opening.groupID)
        #expect(own.groupId == group)
        #expect(try view(of: docs, on: opened.host) === own)

        let added = try addShell(to: own)
        try await change(opened) { manager.renameWorkspaceGroup(groupId: opened.group, name: "Shop") }
        #expect(try followed(group).dismissed.isEmpty)
        try await change(opened) { close(docs) }
        #expect(Set(own.panels.keys) == [added])
        await tearDown(opened.host)
    }
}
