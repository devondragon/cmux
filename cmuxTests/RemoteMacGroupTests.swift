import AppKit
import CMUXMobileCore
import CmuxCloud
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

extension MobileHostAuthorizationTests {
    /// Fork: a laptop opens a host's workspace group, over loopback, with real terminals.
    /// Both are in one app and one window, so the window has the host's group and the laptop's.
    /// `RemoteMacGroupFollowingTests.swift` has the tests of what happens after that.
    @MainActor
    @Suite(.serialized, .exclusiveAppContext, .timeLimit(.minutes(2)))
    struct RemoteMacGroupTests {
        /// A host's group in the shared window, with a paired laptop that sees it.
        struct Opened {
            let host: RemoteMacTestHost
            let id: RemoteMacID
            let group: UUID
            let members: [Workspace]
        }

        /// The workspace that is selected before anything opens. It is in no group.
        let shared = TerminalPortalTestWorkspace()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false
        )
        let laptop = RemoteMacTestLaptop()
        let hook = RemoteMacTestLayoutHook()
        let fault = RemoteMacTestListFault()
        let previousManager = TerminalController.shared.activeTabManagerForCallerNotification()
        let manager: TabManager

        init() throws {
            window.isReleasedWhenClosed = false
            shared.bind(to: window)
            manager = try #require(shared.workspace.owningTabManager)
            TerminalController.shared.setActiveTabManager(manager)
        }

        func makeHost(name: String = "Studio") -> RemoteMacTestHost {
            RemoteMacTestHost(
                registry: .shared,
                profile: RemoteMacProfile(name: name, instanceTag: MobileHostIdentity.instanceTag()),
                handleLayout: { [hook, fault] in
                    if let answer = fault.answer($0) { return answer }
                    if let list = await hook.lateList(for: $0) { return list }
                    if let answer = await hook.createAnswer(for: $0) { return answer }
                    await hook.run(for: $0)
                    return await MobileHostIrxRuntime.shared.deviceWorkspaceLayouts.handle($0)
                }
            )
        }

        func tearDown(_ hosts: RemoteMacTestHost...) async {
            AppDelegate.shared?.debugSetShortcutRoutingFocusedWindowForTesting(nil)
            laptop.tearDown()
            for host in hosts { await host.tearDown() }
            TerminalController.shared.setActiveTabManager(previousManager)
            shared.tearDown()
            window.close()
        }

        // MARK: The host

        func addWorkspace(_ title: String, _ surface: NewWorkspaceInitialSurface = .terminal) throws -> Workspace {
            try #require(manager.addWorkspaceIfActive(
                title: title, initialSurface: surface, select: false, placementOverride: .end, autoWelcomeIfNeeded: false
            ))
        }

        /// Makes the group "Website" of these workspaces, whose first one is the header, and connects a laptop.
        func share(_ members: [Workspace], from host: RemoteMacTestHost? = nil) async throws -> Opened {
            let host = host ?? makeHost()
            let group = try #require(manager.createWorkspaceGroup(
                name: "Website", childWorkspaceIds: members.map(\.id), selectAnchor: false
            ))
            await laptop.hosts.start()
            await host.listen()
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            await waitForGroup(group, of: members, on: host)
            return Opened(host: host, id: id, group: group, members: members)
        }

        func shareThree() async throws -> Opened {
            try await share(["Website", "docs", "blog"].map { try addWorkspace($0) })
        }

        /// Waits until the laptop has the group, and knows which workspaces are in it.
        func waitForGroup(_ group: UUID, of members: [Workspace], on host: RemoteMacTestHost) async {
            let expected = members.map(\.id.uuidString)
            await laptop.wait {
                guard let mirror = laptop.provider(host)?.link.mirror else { return false }
                return mirror.groups.orderedRecords.contains { $0.id == group.uuidString } && expected
                    == mirror.workspaces.orderedRecords.filter { $0.groupID == group.uuidString }.map(\.id)
            }
        }

        /// The tabs of the host's workspaces, which nothing on the laptop may change.
        func tabs(of shared: Opened) -> [Set<UUID>] {
            shared.members.map { Set($0.panels.keys) }
        }

        /// Gives the laptop other records than the host's. The host's own ones don't replace them any more.
        func pretend<Record: MobileSyncRecord>(
            _ records: [Record], in collection: MobileSyncCollectionID, after cursor: MobileSyncCursor?,
            on host: RemoteMacTestHost
        ) throws {
            let cursor = try #require(cursor)
            try #require(laptop.provider(host)).link.handle(MobileEventEnvelope(
                topic: "mobile.sync.delta",
                payloadJSON: try JSONEncoder().encode(MobileSyncDeltaEvent(
                    epoch: cursor.epoch, collection: collection, fromRev: cursor.rev, toRev: cursor.rev + 1_000_000,
                    records: records, removedIDs: []
                )),
                streamID: nil
            ))
        }

        /// Makes the laptop fail to open these workspaces: their only terminal has an ID that none can have.
        func breakTerminals(of workspaces: [Workspace], on host: RemoteMacTestHost) throws {
            let mirror = try #require(laptop.provider(host)).link.mirror.workspaces
            let records = mirror.orderedRecords.filter { record in workspaces.contains { $0.id.uuidString == record.id } }
            #expect(records.count == workspaces.count)
            try pretend(records.map { record in
                WorkspaceSyncRecord(
                    id: record.id, windowID: record.windowID, title: record.title, currentDirectory: nil,
                    isSelected: false, isPinned: false, groupID: record.groupID, preview: nil, previewAt: nil,
                    lastActivityAt: 0, hasUnread: false, sortIndex: record.sortIndex,
                    terminals: [WorkspaceSyncRecord.Terminal(
                        id: "not-a-terminal-\(record.id)", title: "zsh", currentDirectory: nil, isReady: true,
                        isFocused: true
                    )]
                )
            }, in: .workspaces, after: mirror.cursor, on: host)
        }

        // MARK: The laptop

        /// Makes this the window where something new opens. The test app has a window of its own, and while
        /// the screen is locked, macOS makes none the key window.
        func bringToFront(_ window: NSWindow) {
            window.makeKeyAndOrderFront(nil)
            AppDelegate.shared?.debugSetShortcutRoutingFocusedWindowForTesting(window)
        }

        @discardableResult
        func openGroup(
            _ shared: Opened, on id: RemoteMacID? = nil, progress: @escaping @MainActor (Int, Int) -> Void = { _, _ in }
        ) async throws -> RemoteMacGroupOpening {
            bringToFront(window)
            return try await laptop.hosts.openGroup(shared.group.uuidString, on: id ?? shared.id, progress: progress)
        }

        func open(_ member: Workspace, of shared: Opened, focus: Bool = false) async throws {
            bringToFront(window)
            try await laptop.hosts.open(workspaceID: member.id.uuidString, on: shared.id, focus: focus)
        }

        /// The workspaces here that show this workspace of the host.
        func views(of workspace: Workspace, on host: RemoteMacTestHost) -> [Workspace] {
            let ids = Set(laptop.panes(of: host).filter { $0.remoteWorkspaceID == workspace.id.uuidString }.map(\.workspaceID))
            return ids.compactMap(Workspace.liveWorkspace(id:))
        }

        func view(of workspace: Workspace, on host: RemoteMacTestHost) throws -> Workspace {
            let views = views(of: workspace, on: host)
            #expect(views.count == 1)
            return try #require(views.first)
        }

        func localGroup(_ id: UUID?) throws -> WorkspaceGroup {
            try #require(manager.workspaceGroups.first { $0.id == id })
        }

        func titles(in group: UUID?) -> [String?] {
            manager.tabs.filter { $0.groupId == group && group != nil }.map(\.customTitle)
        }

        func close(_ workspace: Workspace) {
            workspace.owningTabManager?.closeWorkspace(workspace, recordHistory: false)
        }

        // MARK: Opening

        @Test func aGroupOpensAsItIsOnTheHost() async throws {
            let members = try ["Website", "docs", "blog"].map { try addWorkspace($0) }
            let source = try #require(members[1].focusedPanelId)
            _ = try #require(members[1].newTerminalSplit(from: source, orientation: .vertical, focus: false))
            let shared = try await share(members)
            manager.setWorkspaceGroupIcon(groupId: shared.group, symbol: "star.fill")
            await laptop.wait {
                laptop.provider(shared.host)?.link.mirror.groups.orderedRecords
                    .contains { $0.iconSymbol == "star.fill" } == true
            }
            let before = tabs(of: shared), requests = shared.host.requests.all.count

            var steps: [[Int]] = []
            let opening = try await openGroup(shared) { steps.append([$0, $1]) }

            #expect(opening.failed.isEmpty)
            #expect(steps == [[0, 3], [1, 3], [2, 3], [3, 3]])
            let group = try localGroup(opening.groupID)
            #expect(group.id != shared.group)
            #expect(group.name == "Website")
            #expect(group.iconSymbol == "star.fill")
            #expect(titles(in: group.id) == ["Website", "docs", "blog"])
            let header = try view(of: members[0], on: shared.host)
            #expect(group.liveAnchorWorkspaceId == header.id)
            #expect(manager.selectedTabId == header.id)
            guard case .split(.vertical, _, _, _) = try view(of: members[1], on: shared.host).deviceWorkspaceLayoutSnapshot() else {
                Issue.record("The split is missing")
                return await tearDown(shared.host)
            }
            let ids = members.map(\.id.uuidString)
            #expect(group.follows == FollowedGroup(
                hostID: shared.id.hex, groupID: shared.group.uuidString, name: "Website", icon: "star.fill",
                header: ids[0], order: ids, opened: Set(ids)
            ))

            // The host has what it had, and wasn't asked for more.
            #expect(tabs(of: shared) == before)
            let methods = Set(shared.host.requests.all.dropFirst(requests).map(\.method))
            #expect(methods.isDisjoint(with: [
                "workspace.create", "mobile.terminal.create", "device.workspace.terminal.create", "mobile.terminal.close",
                "workspace.close",
            ]))
            await tearDown(shared.host)
        }

        @Test func anUnknownIconIsTheDefaultOne() async throws {
            let shared = try await share([try addWorkspace("Website")])
            let mirror = try #require(laptop.provider(shared.host)).link.mirror.groups
            try pretend([GroupSyncRecord(
                id: shared.group.uuidString, name: "\u{202E}Shop\n", isCollapsed: false, isPinned: false,
                iconSymbol: "no.such.symbol", anchorWorkspaceID: shared.members[0].id.uuidString, sortIndex: 0
            )], in: .groups, after: mirror.cursor, on: shared.host)
            let group = try localGroup(await openGroup(shared).groupID)
            #expect(group.iconSymbol == nil)
            #expect(group.name == "Shop")
            #expect(group.follows?.icon == nil)
            await tearDown(shared.host)
        }

        /// The next workspace is the header and is selected.
        @Test func aHeaderThatFailsIsReplaced() async throws {
            let shared = try await shareThree()
            try breakTerminals(of: [shared.members[0]], on: shared.host)
            let opening = try await openGroup(shared)
            #expect(opening.failed == ["Website"])
            let group = try localGroup(opening.groupID)
            #expect(titles(in: group.id) == ["docs", "blog"])
            #expect(group.liveAnchorWorkspaceId == (try view(of: shared.members[1], on: shared.host).id))
            #expect(manager.selectedTabId == group.liveAnchorWorkspaceId)
            #expect(group.follows?.header == nil)
            await tearDown(shared.host)
        }

        @Test func oneThatFailsIsNamedAndTheOthersOpen() async throws {
            let shared = try await share([
                try addWorkspace("Website"), try addWorkspace("\u{202E}do\ncs"), try addWorkspace("blog"),
            ])
            try breakTerminals(of: [shared.members[1]], on: shared.host)
            let count = manager.tabs.count
            let opening = try await openGroup(shared)
            #expect(opening.failed == ["docs"])
            #expect(titles(in: opening.groupID) == ["Website", "blog"])
            // It left nothing behind, and isn't taken for one that the user closed.
            #expect(manager.tabs.count == count + 2)
            let follows = try #require(try localGroup(opening.groupID).follows)
            #expect(follows.opened == [shared.members[0].id.uuidString, shared.members[2].id.uuidString])
            #expect(follows.dismissed.isEmpty)
            await tearDown(shared.host)
        }

        @Test func withoutAnyWorkspaceThereIsNoGroup() async throws {
            let shared = try await shareThree()
            try breakTerminals(of: shared.members, on: shared.host)
            let before = manager.tabs.map(\.id)
            // The host is still connected, so they are named, as when only some fail.
            #expect(try await openGroup(shared) == RemoteMacGroupOpening(groupID: nil, failed: ["Website", "docs", "blog"]))
            #expect(manager.workspaceGroups.map(\.id) == [shared.group])
            #expect(manager.tabs.map(\.id) == before)
            #expect(manager.selectedTabId == self.shared.id)
            await tearDown(shared.host)
        }

        @Test func openingNeedsAConnectionAndAGroup() async throws {
            let shared = try await shareThree()
            await #expect(throws: RemoteMacHosts.Failure.groupNotFound) {
                _ = try await laptop.hosts.openGroup(UUID().uuidString, on: shared.id) { _, _ in }
            }
            laptop.hosts.disconnect(shared.id)
            await #expect(throws: DeviceLinkError.notConnected) { try await openGroup(shared) }
            #expect(manager.workspaceGroups.map(\.id) == [shared.group])
            await tearDown(shared.host)
        }

        @Test func aWorkspaceWithoutATerminalIsLeftOut() async throws {
            let shared = try await share([
                try addWorkspace("Website"), try addWorkspace("preview", .browser), try addWorkspace("blog"),
            ])
            let before = tabs(of: shared)
            let opening = try await openGroup(shared)
            #expect(opening.failed.isEmpty)
            #expect(titles(in: opening.groupID) == ["Website", "blog"])
            #expect(tabs(of: shared) == before)

            // Whoever opens it anyway gets no terminal on the host.
            let provider = try #require(laptop.provider(shared.host))
            let empty = SurfaceRemoteWorkspace(id: UUID().uuidString, name: "empty", index: 0, focused: false)
            await #expect(throws: SurfaceCatalogError.nothingToOpen("empty")) {
                _ = try await TerminalController.openExistingRemoteWorkspace(
                    empty, machine: provider.machine, provider: provider, catalog: laptop.catalog, focus: false,
                    makesTerminal: false
                )
            }
            #expect(shared.host.requests.methods.isDisjoint(with: ["mobile.terminal.create", "workspace.create"]))
            await tearDown(shared.host)
        }

        @Test func aGroupWithoutTerminalsHasNothingToOpen() async throws {
            let shared = try await share([try addWorkspace("Website", .browser)])
            await #expect(throws: SurfaceCatalogError.nothingToOpen("Website")) { try await openGroup(shared) }
            #expect(manager.workspaceGroups.map(\.id) == [shared.group])
            await tearDown(shared.host)
        }

        /// The Connect window gets its words from the errors and names of real hosts.
        @Test func theConnectWindowSaysWhatDidNotOpen() async throws {
            let shared = try await shareThree()
            try breakTerminals(of: [shared.members[1]], on: shared.host)
            let model = RemoteMacConnectModel(hosts: laptop.hosts)
            var opened = 0
            model.onOpened = { opened += 1 }
            bringToFront(window)
            await model.openGroup(shared.group.uuidString, on: shared.id)
            #expect(model.notices.map(\.text) == ["docs of Website couldn't be opened."])
            #expect(opened == 0)
            let group = try #require(manager.workspaceGroups.first { $0.follows != nil })
            #expect(titles(in: group.id) == ["Website", "blog"])
            await tearDown(shared.host)
        }

        /// A host that means harm. The session here is saved with what a followed group knows of the host.
        @Test func aGroupWithAnIDThatIsTooLongDoesNotOpen() async throws {
            let shared = try await shareThree()
            let group = shared.group.uuidString
            let mirror = try #require(laptop.provider(shared.host)).link.mirror.workspaces
            let record = try #require(mirror.orderedRecords.first { $0.id == shared.members[2].id.uuidString })
            try pretend([WorkspaceSyncRecord(
                id: String(repeating: "x", count: 5000), windowID: record.windowID, title: "long", currentDirectory: nil,
                isSelected: false, isPinned: false, groupID: group, preview: nil, previewAt: nil, lastActivityAt: 0,
                hasUnread: false, sortIndex: record.sortIndex + 1, terminals: record.terminals
            )], in: .workspaces, after: mirror.cursor, on: shared.host)
            let before = manager.tabs.map(\.id)
            let model = RemoteMacConnectModel(hosts: laptop.hosts)
            bringToFront(window)
            await model.openGroup(group, on: shared.id)
            // Any existing sentence is good enough for that.
            #expect(model.notices.map(\.text) == [
                "No workspace of Website has a terminal, so there is nothing to open.",
            ])
            #expect(manager.tabs.map(\.id) == before)
            #expect(manager.workspaceGroups.map(\.id) == [shared.group])

            // One that isn't a UUID is no group of the host.
            let groups = try #require(laptop.provider(shared.host)).link.mirror.groups
            let real = try #require(groups.orderedRecords.first { $0.id == group })
            try pretend([GroupSyncRecord(
                id: "not-a-group", name: "Other", isCollapsed: false, isPinned: false, anchorWorkspaceID: nil,
                sortIndex: real.sortIndex + 1
            )], in: .groups, after: groups.cursor, on: shared.host)
            let link = try #require(laptop.provider(shared.host)).link
            #expect(HostGroupList(groupID: group, mirror: link.mirror).group?.name == "Website")
            #expect(HostGroupList(groupID: "not-a-group", mirror: link.mirror).group == nil)
            await tearDown(shared.host)
        }

        @Test func theConnectWindowSaysThatAGroupHasNoTerminals() async throws {
            let shared = try await share([try addWorkspace("Website", .browser)])
            let model = RemoteMacConnectModel(hosts: laptop.hosts)
            bringToFront(window)
            await model.openGroup(shared.group.uuidString, on: shared.id)
            #expect(model.notices.map(\.text) == [
                "No workspace of Website has a terminal, so there is nothing to open.",
            ])
            await tearDown(shared.host)
        }

        /// The laptop has decided to open it when its last terminal ends.
        @Test func aTerminalThatEndsMeanwhileIsNoFailure() async throws {
            let shared = try await shareThree()
            let docs = shared.members[1]
            let terminal = try #require(docs.focusedPanelId)
            hook.whileOpening(docs) {
                let pane = docs.bonsplitController.allPaneIds.first
                #expect(pane.flatMap { docs.newBrowserSurface(inPane: $0, focus: false) } != nil)
                #expect(docs.closePanel(terminal, force: true))
                await laptop.wait {
                    laptop.provider(shared.host)?.link.mirror.workspaces.orderedRecords
                        .first { $0.id == docs.id.uuidString }?.terminals.isEmpty == true
                }
            }
            let count = manager.tabs.count
            let opening = try await openGroup(shared)
            #expect(opening.failed.isEmpty)
            #expect(titles(in: opening.groupID) == ["Website", "blog"])
            #expect(manager.tabs.count == count + 2)
            #expect(docs.panels.count == 1)
            #expect(try localGroup(opening.groupID).follows?.dismissed.isEmpty == true)
            await tearDown(shared.host)
        }

        /// The laptop loses the host's list while the group opens, so it can't look up the last ones.
        @Test func whatCannotBeLookedUpIsNamed() async throws {
            let names = ["Website", "docs", "blog", "shop"]
            let shared = try await share(names.map { try addWorkspace($0) })
            hook.whileOpening(shared.members[1]) { fault.makesForget.turnOn() }
            var stepsWithoutList = 0
            let opening = try await openGroup(shared) { _, _ in
                if laptop.provider(shared.host)?.link.terminalList != .current { stepsWithoutList += 1 }
            }
            // The others aren't tried one by one.
            #expect(stepsWithoutList == 1)
            #expect(laptop.provider(shared.host)?.link.isConnected == true)
            #expect(laptop.provider(shared.host)?.info.remoteWorkspaces == nil)
            #expect(opening.failed.contains("shop"))
            #expect(titles(in: opening.groupID).compactMap { $0 } + opening.failed == names)
            await tearDown(shared.host)
        }

        @Test func aFullWindowTakesWhatFits() async throws {
            let shared = try await shareThree()
            let provider = try #require(laptop.provider(shared.host))
            let paired = try #require(laptop.entry(shared.id)).host
            func follower(room: Int) -> RemoteMacGroupFollower {
                RemoteMacGroupFollower(
                    catalog: laptop.catalog, managers: { [manager] in [manager] }, windowLimit: manager.tabs.count + room
                )
            }
            await #expect(throws: SavedWorkspaceGroupError.self) {
                _ = try await follower(room: 0).open(
                    groupID: shared.group.uuidString, on: paired, provider: provider, in: manager
                ) { _, _ in }
            }
            #expect(manager.workspaceGroups.map(\.id) == [shared.group])

            var steps: [[Int]] = []
            let opening = try await follower(room: 1).open(
                groupID: shared.group.uuidString, on: paired, provider: provider, in: manager
            ) { steps.append([$0, $1]) }
            // Once it is full, the others aren't tried one by one. A host can list thousands.
            #expect(steps == [[0, 3], [1, 3], [3, 3]])
            #expect(opening.failed == ["docs", "blog"])
            #expect(opening.windowLimit == manager.tabs.count)
            #expect(titles(in: opening.groupID) == ["Website"])
            await tearDown(shared.host)
        }

        /// It has nothing to do with the group's own trouble.
        @Test func aConnectionLostBeforeTheFirstOneIsAnError() async throws {
            let shared = try await shareThree()
            hook.whileOpening(shared.members[0]) { laptop.hosts.disconnect(shared.id) }
            await #expect(throws: DeviceLinkError.notConnected) { try await openGroup(shared) }
            #expect(manager.workspaceGroups.map(\.id) == [shared.group])
            await tearDown(shared.host)
        }

        enum Elsewhere: CaseIterable, Sendable { case window, group, groupAndNoTerminal }

        /// The user opened them one by one, and gets no second copy and no empty promise.
        @Test(arguments: Elsewhere.allCases)
        func aGroupThatIsOpenElsewhereSaysSo(_ place: Elsewhere) async throws {
            var members = try ["Website", "docs"].map { try addWorkspace($0) }
            if place == .groupAndNoTerminal { members.append(try addWorkspace("preview", .browser)) }
            let shared = try await share(members)
            for member in members.prefix(2) { try await open(member, of: shared) }
            let views = try members.prefix(2).map { try view(of: $0, on: shared.host) }
            let other = TerminalPortalTestWorkspace()
            let otherWindow = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
                defer: false
            )
            otherWindow.isReleasedWhenClosed = false
            other.bind(to: otherWindow)
            if place == .window {
                bringToFront(otherWindow)
            } else {
                _ = manager.createWorkspaceGroup(name: "Mine", childWorkspaceIds: views.map(\.id), selectAnchor: false)
                bringToFront(window)
            }
            let groups = manager.workspaceGroups.map(\.id)

            let model = RemoteMacConnectModel(hosts: laptop.hosts)
            var opened = 0
            model.onOpened = { opened += 1 }
            await model.openGroup(shared.group.uuidString, on: shared.id)
            #expect(model.notices.map(\.text) == [
                "The workspaces of Website are already open in other windows or groups. Close them there, then open Website again.",
            ])
            #expect(opened == 0)
            #expect(manager.workspaceGroups.map(\.id) == groups)
            #expect(other.workspace.owningTabManager?.workspaceGroups.isEmpty == true)
            for (member, view) in zip(members, views) { #expect(try self.view(of: member, on: shared.host) === view) }
            other.tearDown()
            otherWindow.close()
            await tearDown(shared.host)
        }

        /// The user doesn't want them, and knows why there is no group.
        @Test func aGroupWhoseWorkspacesAreClosedAtOnceIsNoFailure() async throws {
            let shared = try await share([try addWorkspace("Website"), try addWorkspace("docs")])
            let before = Set(manager.tabs.map(\.id))
            let closing = Task {
                var count = 0
                while count < 2, !Task.isCancelled {
                    if let new = manager.tabs.first(where: { !before.contains($0.id) }) {
                        close(new)
                        count += 1
                    }
                    await Task.yield()
                }
            }
            let opening = try await openGroup(shared)
            #expect(opening == RemoteMacGroupOpening(groupID: nil, failed: []))
            #expect(Set(manager.tabs.map(\.id)) == before)
            closing.cancel()
            await closing.value
            await tearDown(shared.host)
        }

        // MARK: Without a window

        enum Way: CaseIterable, Sendable { case open, openGroup }

        /// As with New Workspace, a window comes up, and only what was asked for is in it.
        @Test(arguments: Way.allCases)
        func aWindowIsMadeWhenThereIsNone(_ way: Way) async throws {
            let shared = try await shareThree()
            laptop.windows.isEmpty = true
            let model = RemoteMacConnectModel(hosts: laptop.hosts)
            var opened = 0
            model.onOpened = { opened += 1 }
            switch way {
            case .open: await model.open(workspaceID: shared.members[1].id.uuidString, on: shared.id)
            case .openGroup: await model.openGroup(shared.group.uuidString, on: shared.id)
            }
            #expect(model.notices.isEmpty)
            #expect(opened == 1)
            #expect(laptop.windows.made.count == 1)
            #expect(laptop.windows.closed.isEmpty)
            #expect(manager.workspaceGroups.map(\.id) == [shared.group])
            if let new = laptop.windows.made.first {
                #expect(new.tabs.map(\.customTitle) == (way == .open ? ["docs"] : ["Website", "docs", "blog"]))
                #expect(new.workspaceGroups.map(\.name) == (way == .open ? [] : ["Website"]))
                #expect(new.selectedTabId == new.tabs.first?.id)
                RemoteMacAppWindows().close(new)
            }
            await tearDown(shared.host)
        }

        /// A window with nothing but a shell would be a riddle.
        @Test(arguments: Way.allCases)
        func aWindowThatStaysEmptyGoesAway(_ way: Way) async throws {
            let shared = try await shareThree()
            try breakTerminals(of: shared.members, on: shared.host)
            laptop.windows.isEmpty = true
            let model = RemoteMacConnectModel(hosts: laptop.hosts)
            switch way {
            case .open: await model.open(workspaceID: shared.members[1].id.uuidString, on: shared.id)
            case .openGroup: await model.openGroup(shared.group.uuidString, on: shared.id)
            }
            #expect(model.notices.count == 1)
            #expect(laptop.windows.made.count == 1)
            #expect(laptop.windows.closed.map(ObjectIdentifier.init) == laptop.windows.made.map(ObjectIdentifier.init))
            #expect(laptop.windows.made.allSatisfy { AppDelegate.shared?.windowId(for: $0) == nil })
            await tearDown(shared.host)
        }

        /// What the user does in the new window, and whether the opening ends well.
        struct Use: Sendable {
            enum Sign: CaseIterable, Sendable { case wasKey, secondPanel, runningCommand }

            let sign: Sign
            let endsWell: Bool

            static let all = Sign.allCases.flatMap { sign in [true, false].map { Use(sign: sign, endsWell: $0) } }
        }

        /// The user can start something in the new window's shell while the host takes its time, and leave again.
        @Test(arguments: Way.allCases, Use.all)
        func aNewWindowThatWasUsedKeepsItsShell(_ way: Way, _ use: Use) async throws {
            let shared = try await shareThree()
            if !use.endsWell { try breakTerminals(of: shared.members, on: shared.host) }
            laptop.windows.isEmpty = true
            var shell: UUID?
            let member = shared.members[way == .open ? 1 : 0]
            hook.whileOpening(member) {
                guard let workspace = laptop.windows.made.last?.tabs.first, let panel = workspace.focusedPanelId,
                      let pane = workspace.bonsplitController.allPaneIds.first else {
                    Issue.record("There is no new window")
                    return
                }
                shell = workspace.id
                switch use.sign {
                case .wasKey: laptop.windows.use()
                case .secondPanel: #expect(workspace.newTerminalSurface(inPane: pane, focus: false) != nil)
                case .runningCommand:
                    // The new shell reports its first prompt by itself, which would end the command.
                    let deadline = ContinuousClock.now + .seconds(10)
                    while workspace.panelShellActivityStates[panel] != .promptIdle, ContinuousClock.now < deadline {
                        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
                    }
                    workspace.updatePanelShellActivityState(panelId: panel, state: .commandRunning)
                }
            }
            let model = RemoteMacConnectModel(hosts: laptop.hosts)
            switch way {
            case .open: await model.open(workspaceID: member.id.uuidString, on: shared.id)
            case .openGroup: await model.openGroup(shared.group.uuidString, on: shared.id)
            }
            #expect(model.notices.count == (use.endsWell ? 0 : 1))
            #expect(laptop.windows.closed.isEmpty)
            let new = try #require(laptop.windows.made.last)
            #expect(shell != nil && new.tabs.contains { $0.id == shell })
            #expect(new.tabs.count == (!use.endsWell ? 1 : way == .open ? 2 : 4))
            #expect((new.selectedTabId == shell) == !use.endsWell)
            RemoteMacAppWindows().close(new)
            await tearDown(shared.host)
        }

        /// The user knows why nothing opened.
        @Test(arguments: Way.allCases)
        func closingTheNewWindowIsNoFailure(_ way: Way) async throws {
            let shared = try await shareThree()
            laptop.windows.isEmpty = true
            let member = shared.members[way == .open ? 1 : 0], before = manager.tabs.map(\.id)
            hook.whileOpening(member) {
                if let new = laptop.windows.made.last { laptop.windows.close(new) }
            }
            let model = RemoteMacConnectModel(hosts: laptop.hosts)
            switch way {
            case .open: await model.open(workspaceID: member.id.uuidString, on: shared.id)
            case .openGroup: await model.openGroup(shared.group.uuidString, on: shared.id)
            }
            #expect(model.notices.isEmpty)
            #expect(laptop.windows.made.count == 1)
            #expect(laptop.windows.closed.count == 1)
            #expect(manager.tabs.map(\.id) == before)
            #expect(laptop.panes(of: shared.host).isEmpty)
            await tearDown(shared.host)
        }

        /// The Connect window stays and says so. Before, it closed as if the user had closed the workspace.
        @Test(arguments: Way.allCases)
        func withoutAWindowItSaysSo(_ way: Way) async throws {
            let shared = try await shareThree()
            laptop.windows.isEmpty = true
            laptop.windows.cannotMake = true
            let model = RemoteMacConnectModel(hosts: laptop.hosts)
            var opened = 0
            model.onOpened = { opened += 1 }
            switch way {
            case .open: await model.open(workspaceID: shared.members[1].id.uuidString, on: shared.id)
            case .openGroup: await model.openGroup(shared.group.uuidString, on: shared.id)
            }
            #expect(model.notices.map(\.text) == [
                "dmux couldn't open a window. Open one with File > New Window, then try again.",
            ])
            #expect(opened == 0)
            await tearDown(shared.host)
        }

        /// AppKit doesn't publish it.
        private func waitForSheet(of window: NSWindow, isOpen: Bool) async {
            let deadline = ContinuousClock.now + .seconds(10)
            while (window.attachedSheet != nil) != isOpen, ContinuousClock.now < deadline {
                await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            }
            #expect((window.attachedSheet != nil) == isOpen)
        }

        /// A pairing code must not end up in a terminal.
        @Test func openLeavesTheKeyboardToAForm() async throws {
            let shared = try await shareThree()
            let controller = RemoteMacConnectWindowController(hosts: laptop.hosts)
            bringToFront(window)
            await controller.show().value
            let connect = try #require(controller.window)
            var front: NSWindow? { NSApp.orderedWindows.first { $0 === connect || $0 === window } }
            controller.model?.startPairing()
            await waitForSheet(of: connect, isOpen: true)
            #expect(front === connect)

            // Once as a new one, and once when it is open already.
            for member in [shared.members[1], shared.members[2], shared.members[1]] {
                try await laptop.hosts.open(workspaceID: member.id.uuidString, on: shared.id, focus: true)
                #expect(manager.selectedTabId == (try view(of: member, on: shared.host).id))
                #expect(front === connect)
            }
            controller.model?.endPairing()
            await waitForSheet(of: connect, isOpen: false)
            try await laptop.hosts.open(workspaceID: shared.members[2].id.uuidString, on: shared.id, focus: true)
            #expect(front === window)
            connect.close()
            await tearDown(shared.host)
        }

        @Test func whatIsOpenAlreadyIsUsedAsItIs() async throws {
            let shared = try await share(["Website", "docs", "blog", "shop"].map { try addWorkspace($0) })
            for member in [shared.members[1], shared.members[3]] {
                try await open(member, of: shared)
            }
            let docs = try view(of: shared.members[1], on: shared.host)
            // The user has this one in a group of their own.
            let shop = try view(of: shared.members[3], on: shared.host)
            let own = try #require(manager.createWorkspaceGroup(name: "Mine", childWorkspaceIds: [shop.id], selectAnchor: false))

            let opening = try await openGroup(shared)
            #expect(opening.failed.isEmpty)
            #expect(titles(in: opening.groupID) == ["Website", "docs", "blog"])
            #expect(try view(of: shared.members[1], on: shared.host) === docs)
            #expect(try view(of: shared.members[3], on: shared.host) === shop)
            #expect(shop.groupId == own)
            #expect(try localGroup(opening.groupID).follows?.dismissed == [shared.members[3].id.uuidString])
            await tearDown(shared.host)
        }

        // MARK: While it opens

        @Test func oneClosedHereMeanwhileStaysClosed() async throws {
            let shared = try await shareThree()
            hook.whileOpening(shared.members[2]) {
                for view in views(of: shared.members[1], on: shared.host) { close(view) }
            }
            let before = tabs(of: shared)
            let opening = try await openGroup(shared)
            #expect(opening.failed.isEmpty)
            #expect(titles(in: opening.groupID) == ["Website", "blog"])
            #expect(try localGroup(opening.groupID).follows?.dismissed == [shared.members[1].id.uuidString])
            #expect(tabs(of: shared) == before)
            await tearDown(shared.host)
        }

        @Test func theUsersSelectionAndFocusStay() async throws {
            let shared = try await shareThree()
            let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
            window.contentView?.addSubview(field)
            hook.whileOpening(shared.members[1]) {
                // The header was selected as soon as it was there.
                #expect(manager.selectedTabId == views(of: shared.members[0], on: shared.host).first?.id)
                manager.selectWorkspace(self.shared.workspace)
                #expect(window.makeFirstResponder(field))
            }
            let opening = try await openGroup(shared)
            #expect(titles(in: opening.groupID) == ["Website", "docs", "blog"])
            #expect(manager.selectedTabId == self.shared.id)
            #expect(window.firstResponder === field)
            await tearDown(shared.host)
        }

        /// The user is somewhere else before the header is there.
        @Test func aHeaderThatComesLaterDoesNotTakeTheSelection() async throws {
            let shared = try await shareThree()
            let other = try addWorkspace("Other")
            hook.whileOpening(shared.members[0]) { manager.selectWorkspace(other) }
            let opening = try await openGroup(shared)
            #expect(titles(in: opening.groupID) == ["Website", "docs", "blog"])
            #expect(manager.selectedTabId == other.id)
            await tearDown(shared.host)
        }

        /// The new workspace is selected in its own window. That window comes to the front, and its terminal gets the
        /// keyboard, only if the user waited in the Connect window.
        @Test(arguments: Way.allCases, [true, false])
        func aWindowThatTheUserWentToStaysInFront(_ way: Way, isUserElsewhere: Bool) async throws {
            let shared = try await shareThree()
            let other = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
                defer: false
            )
            other.isReleasedWhenClosed = false
            let terminals = TerminalPortalTestWorkspace()
            terminals.bind(to: other)
            let keyboard = try #require(AppDelegate.shared?.keyboardFocusCoordinator(for: window))
            hook.whileOpening(shared.members[1]) {
                other.makeKeyAndOrderFront(nil)
                // Something else in the window has the keyboard.
                keyboard.noteRightSidebarInteraction(mode: .feed)
                laptop.windows.isUserElsewhere = isUserElsewhere
            }
            let target: Workspace
            switch way {
            case .openGroup:
                let opening = try await openGroup(shared)
                #expect(opening.failed.isEmpty)
                let group = try #require(opening.groupID)
                target = try #require(manager.workspaceGroupAnchor(for: group))
            case .open:
                try await open(shared.members[1], of: shared, focus: true)
                target = try view(of: shared.members[1], on: shared.host)
            }
            #expect(manager.selectedTabId == target.id)
            #expect(NSApp.orderedWindows.first { $0 === other || $0 === window } === (isUserElsewhere ? other : window))
            let panel = try #require(target.focusedPanelId)
            #expect(keyboard.allowsTerminalFocus(workspaceId: target.id, panelId: panel) == !isUserElsewhere)

            // The same when it is open already.
            laptop.windows.isUserElsewhere = !isUserElsewhere
            manager.selectWorkspace(self.shared.workspace)
            other.orderFront(nil)
            switch way {
            case .openGroup: _ = try await laptop.hosts.openGroup(shared.group.uuidString, on: shared.id) { _, _ in }
            case .open: try await laptop.hosts.open(workspaceID: shared.members[1].id.uuidString, on: shared.id, focus: true)
            }
            #expect(manager.selectedTabId == target.id)
            #expect(NSApp.orderedWindows.first { $0 === other || $0 === window } === (isUserElsewhere ? window : other))
            terminals.tearDown()
            other.close()
            await tearDown(shared.host)
        }

        /// The app's own check, which the test above replaces.
        @Test func aUserInATerminalWindowOrAnotherAppIsElsewhere() async throws {
            let connect = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
            connect.isReleasedWhenClosed = false
            #expect(!RemoteMacAppWindows.isUserElsewhere(isAppActive: true, keyWindow: connect))
            #expect(RemoteMacAppWindows.isUserElsewhere(isAppActive: false, keyWindow: connect))
            #expect(RemoteMacAppWindows.isUserElsewhere(isAppActive: true, keyWindow: window))
            #expect(RemoteMacAppWindows.isUserElsewhere(isAppActive: true, keyWindow: nil))
            await tearDown()
        }

        @Test func aLostConnectionKeepsWhatIsOpen() async throws {
            let shared = try await shareThree()
            hook.whileOpening(shared.members[1]) {
                laptop.hosts.disconnect(shared.id)
            }
            let opening = try await openGroup(shared)
            #expect(opening.failed == ["docs", "blog"])
            #expect(titles(in: opening.groupID) == ["Website"])
            let follows = try #require(try localGroup(opening.groupID).follows)
            #expect(follows.opened == [shared.members[0].id.uuidString])
            #expect(follows.dismissed.isEmpty)
            #expect(follows.order == shared.members.map(\.id.uuidString))

            // Once more, and the rest is there.
            await laptop.connect(shared.id)
            await waitForGroup(shared.group, of: shared.members, on: shared.host)
            let again = try await openGroup(shared)
            #expect(again == RemoteMacGroupOpening(groupID: opening.groupID, failed: []))
            #expect(titles(in: opening.groupID) == ["Website", "docs", "blog"])
            await tearDown(shared.host)
        }

        /// All that is left has failed at once. A host can list thousands and then hang up.
        @Test func aLostConnectionEndsTheOpeningAtOnce() async throws {
            let names = ["Website", "docs", "blog", "shop", "news"]
            let shared = try await share(names.map { try addWorkspace($0) })
            hook.whileOpening(shared.members[1]) { laptop.hosts.disconnect(shared.id) }
            var steps: [[Int]] = []
            let opening = try await openGroup(shared) { steps.append([$0, $1]) }
            #expect(steps == [[0, 5], [1, 5], [5, 5]])
            #expect(opening.failed == ["docs", "blog", "shop", "news"])
            #expect(opening.windowLimit == nil)
            #expect(titles(in: opening.groupID) == ["Website"])

            // The next connection brings the rest by itself.
            await laptop.connect(shared.id)
            await waitForGroup(shared.group, of: shared.members, on: shared.host)
            await finishPasses(shared.id)
            #expect(titles(in: opening.groupID) == names)
            #expect(try localGroup(opening.groupID).follows?.dismissed.isEmpty == true)
            await tearDown(shared.host)
        }

        /// Nothing more is tried for it.
        @Test func aClosedWindowEndsTheOpeningAtOnce() async throws {
            let shared = try await shareThree(), before = manager.tabs.map(\.id)
            laptop.windows.isEmpty = true
            hook.whileOpening(shared.members[0]) {
                if let new = laptop.windows.made.last { laptop.windows.close(new) }
            }
            var steps: [[Int]] = []
            let opening = try await openGroup(shared) { steps.append([$0, $1]) }
            #expect(steps == [[0, 3]])
            #expect(opening == RemoteMacGroupOpening(groupID: nil, failed: []))
            #expect(laptop.windows.closed.count == 1)
            #expect(manager.tabs.map(\.id) == before)
            await tearDown(shared.host)
        }

        /// A host that means harm. A terminal is in one workspace, so the others have none. Trying thousands of those
        /// would block this Mac.
        @Test func workspacesThatNameTheSameTerminalAreNotTried() async throws {
            let shared = try await shareThree()
            let mirror = try #require(laptop.provider(shared.host)).link.mirror.workspaces
            let record = try #require(mirror.orderedRecords.first { $0.id == shared.members[2].id.uuidString })
            try pretend(["shop", "news"].map { title in
                WorkspaceSyncRecord(
                    id: UUID().uuidString, windowID: record.windowID, title: title, currentDirectory: nil,
                    isSelected: false, isPinned: false, groupID: shared.group.uuidString, preview: nil, previewAt: nil,
                    lastActivityAt: 0, hasUnread: false, sortIndex: record.sortIndex + 1, terminals: record.terminals
                )
            }, in: .workspaces, after: mirror.cursor, on: shared.host)
            var steps: [[Int]] = []
            let opening = try await openGroup(shared) { steps.append([$0, $1]) }
            #expect(steps == [[0, 3], [1, 3], [2, 3], [3, 3]])
            #expect(opening.failed.isEmpty)
            #expect(titles(in: opening.groupID) == ["Website", "docs", "blog"])
            await tearDown(shared.host)
        }

        /// The user deletes the group at the first moment after the laptop has made a workspace for it. That one
        /// is in the group by then, with all of its tabs, so it goes too.
        @Test func aGroupDeletedWhileItOpensLeavesNothing() async throws {
            let members = try ["Website", "docs", "blog"].map { try addWorkspace($0) }
            for _ in 0..<2 {
                let source = try #require(members[1].focusedPanelId)
                _ = try #require(members[1].newTerminalSplit(from: source, orientation: .vertical, focus: false))
            }
            let shared = try await share(members), before = manager.tabs.map(\.id)
            var deleted = 0
            func deleteOnceDocsIsMade() {
                withObservationTracking { _ = manager.tabs } onChange: {
                    // The change isn't there yet. This comes as soon as the main thread is free.
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            let made = manager.tabs.filter { !before.contains($0.id) }
                            guard made.count == 2 else { return deleteOnceDocsIsMade() }
                            guard let group = made[0].groupId else {
                                Issue.record("The first one isn't in a group")
                                return
                            }
                            deleted = manager.deleteWorkspaceGroup(groupId: group, recordHistory: false)
                        }
                    }
                }
            }
            deleteOnceDocsIsMade()
            #expect(try await openGroup(shared) == RemoteMacGroupOpening(groupID: nil, failed: []))
            #expect(deleted == 2)
            await finishPasses(shared.id)
            #expect(manager.tabs.map(\.id) == before)
            #expect(manager.workspaceGroups.map(\.id) == [shared.group])
            #expect(shared.host.requests.methods.isDisjoint(with: Self.changingRequests))
            await tearDown(shared.host)
        }

        @Test func anUngroupedGroupGetsNothingMore() async throws {
            let shared = try await shareThree()
            hook.whileOpening(shared.members[1]) {
                guard let group = views(of: shared.members[0], on: shared.host).first?.groupId else {
                    Issue.record("The first workspace isn't in a group")
                    return
                }
                manager.ungroupWorkspaceGroup(groupId: group)
            }
            #expect(try await openGroup(shared) == RemoteMacGroupOpening(groupID: nil, failed: []))
            #expect(manager.workspaceGroups.map(\.id) == [shared.group])
            #expect(try view(of: shared.members[0], on: shared.host).groupId == nil)
            #expect(views(of: shared.members[1], on: shared.host).isEmpty)
            #expect(views(of: shared.members[2], on: shared.host).isEmpty)
            await tearDown(shared.host)
        }

        /// The user ungroups while the laptop asks for the host's list. A new followed group would undo that.
        @Test(arguments: Way.allCases)
        func anUngroupedGroupDoesNotComeBack(_ way: Way) async throws {
            let shared = try await shareThree()
            let opening = try await openGroup(shared)
            let group = try #require(opening.groupID)
            close(try view(of: shared.members[1], on: shared.host))
            laptop.hosts.disconnect(shared.id)
            fault.refuses.turnOn()
            await laptop.connect(shared.id)
            await laptop.wait { laptop.provider(shared.host)?.link.terminalList == .failed }
            fault.refuses.turnOff()
            hook.beforeTheNextListArrives { list in
                manager.ungroupWorkspaceGroup(groupId: group)
                return list
            }
            let before = manager.tabs.map(\.id)
            switch way {
            case .openGroup: #expect(try await openGroup(shared) == RemoteMacGroupOpening(groupID: nil, failed: []))
            case .open:
                await #expect(throws: RemoteMacGroupError.closedHere) {
                    try await open(shared.members[1], of: shared, focus: true)
                }
            }
            await finishPasses(shared.id)
            #expect(manager.workspaceGroups.map(\.id) == [shared.group])
            #expect(Set(manager.tabs.map(\.id)) == Set(before))

            // Asked again, it makes a new one.
            #expect(titles(in: try await openGroup(shared).groupID) == ["Website", "docs", "blog"])
            await tearDown(shared.host)
        }

        @Test func aSecondClickMakesNoSecondCopy() async throws {
            let shared = try await shareThree()
            async let first = openGroup(shared)
            async let second = openGroup(shared)
            async let single: Void = open(shared.members[2], of: shared)
            let openings = try await [first, second]
            try await single
            #expect(openings[0].groupID != nil)
            #expect(openings[0] == openings[1])
            for member in shared.members { #expect(views(of: member, on: shared.host).count == 1) }
            #expect(manager.workspaceGroups.count == 2)
            await tearDown(shared.host)
        }

        @Test func twoHostsGiveTwoGroups() async throws {
            let shared = try await shareThree()
            let host = makeHost(name: "Mini")
            await host.listen()
            let id = try await laptop.addPairing(with: host, at: "mini.local")
            await laptop.connect(id)
            await waitForGroup(shared.group, of: shared.members, on: host)

            let first = try await openGroup(shared)
            let second = try await openGroup(shared, on: id)
            #expect(first.groupID != second.groupID)
            for (opening, hostID) in [(first, shared.id), (second, id)] {
                let group = try localGroup(opening.groupID)
                #expect(group.name == "Website")
                #expect(group.follows?.hostID == hostID.hex)
                #expect(titles(in: group.id) == ["Website", "docs", "blog"])
            }
            await tearDown(shared.host, host)
        }

        // MARK: Opening again

        @Test func openGroupBringsBackWhatIsMissing() async throws {
            let shared = try await shareThree()
            let opening = try await openGroup(shared)
            let blog = try view(of: shared.members[2], on: shared.host)
            close(try view(of: shared.members[1], on: shared.host))
            manager.removeWorkspaceFromGroup(workspaceId: blog.id)
            manager.selectWorkspace(self.shared.workspace)
            // The user's own name stays, because the host's is still the same.
            manager.renameWorkspaceGroup(groupId: try #require(opening.groupID), name: "Mine")

            #expect(try await openGroup(shared) == opening)
            #expect(titles(in: opening.groupID) == ["Website", "docs", "blog"])
            #expect(try view(of: shared.members[2], on: shared.host) === blog)
            #expect(manager.selectedTabId == (try view(of: shared.members[0], on: shared.host).id))
            #expect(manager.workspaceGroups.count == 2)
            let group = try localGroup(opening.groupID)
            #expect(group.name == "Mine")
            #expect(group.follows?.dismissed.isEmpty == true)
            #expect(group.follows?.opened == Set(shared.members.map(\.id.uuidString)))
            await tearDown(shared.host)
        }

        enum Return: CaseIterable, Sendable { case openGroup, open }

        /// The next member became the header when it was closed.
        @Test(arguments: Return.allCases)
        func aHeaderThatComesBackIsTheHeaderAgain(_ way: Return) async throws {
            let shared = try await shareThree()
            let opening = try await openGroup(shared)
            close(try view(of: shared.members[0], on: shared.host))
            #expect(try localGroup(opening.groupID).liveAnchorWorkspaceId == (try view(of: shared.members[1], on: shared.host).id))
            manager.selectWorkspace(self.shared.workspace)

            switch way {
            case .openGroup: #expect(try await openGroup(shared) == opening)
            case .open: try await open(shared.members[0], of: shared)
            }
            let header = try view(of: shared.members[0], on: shared.host)
            let group = try localGroup(opening.groupID)
            #expect(group.liveAnchorWorkspaceId == header.id)
            #expect(group.follows?.header == shared.members[0].id.uuidString)
            #expect(titles(in: group.id) == ["Website", "docs", "blog"])
            #expect(manager.selectedTabId == (way == .openGroup ? header.id : self.shared.id))
            await tearDown(shared.host)
        }

        @Test func aHeaderThatTheUserChoseStays() async throws {
            let shared = try await shareThree()
            let opening = try await openGroup(shared)
            let docs = try view(of: shared.members[1], on: shared.host)
            manager.setWorkspaceGroupAnchor(groupId: try #require(opening.groupID), workspaceId: docs.id)
            close(try view(of: shared.members[2], on: shared.host))
            manager.selectWorkspace(self.shared.workspace)

            #expect(try await openGroup(shared) == opening)
            #expect(try localGroup(opening.groupID).liveAnchorWorkspaceId == docs.id)
            #expect(manager.selectedTabId == docs.id)
            #expect(Set(titles(in: opening.groupID)) == ["Website", "docs", "blog"])
            await tearDown(shared.host)
        }

        @Test func aWorkspaceInAnotherWindowStaysThere() async throws {
            let shared = try await shareThree()
            let opening = try await openGroup(shared)
            let docs = try view(of: shared.members[1], on: shared.host)
            let (other, otherWindow) = try moveToAnotherWindow(docs)

            #expect(try await openGroup(shared) == opening)
            #expect(try view(of: shared.members[1], on: shared.host) === docs)
            #expect(docs.owningTabManager === other.workspace.owningTabManager)
            #expect(titles(in: opening.groupID) == ["Website", "blog"])
            #expect(try localGroup(opening.groupID).follows?.dismissed == [shared.members[1].id.uuidString])

            // Open shows it where it is.
            #expect(docs.owningTabManager?.selectedTabId != docs.id)
            try await open(shared.members[1], of: shared, focus: true)
            #expect(docs.owningTabManager?.selectedTabId == docs.id)
            #expect(views(of: shared.members[1], on: shared.host).count == 1)
            close(docs)
            other.tearDown()
            otherWindow.close()
            await tearDown(shared.host)
        }

        func moveToAnotherWindow(_ workspace: Workspace) throws -> (TerminalPortalTestWorkspace, NSWindow) {
            let other = TerminalPortalTestWorkspace()
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .closable],
                backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            other.bind(to: window)
            let app = try #require(AppDelegate.shared)
            let manager = try #require(other.workspace.owningTabManager)
            let id = try #require(app.windowId(for: manager))
            #expect(app.moveWorkspaceToWindow(workspaceId: workspace.id, windowId: id, focus: false))
            return (other, window)
        }

        // MARK: A single workspace

        @Test func openSelectsWhatIsOpen() async throws {
            let shared = try await shareThree()
            let opening = try await openGroup(shared)
            let docs = try view(of: shared.members[1], on: shared.host)
            manager.selectWorkspace(self.shared.workspace)
            try await open(shared.members[1], of: shared)
            #expect(manager.selectedTabId == self.shared.id)
            try await open(shared.members[1], of: shared, focus: true)
            #expect(manager.selectedTabId == docs.id)

            // Moved out of the group, it stays out.
            manager.removeWorkspaceFromGroup(workspaceId: docs.id)
            manager.selectWorkspace(self.shared.workspace)
            try await open(shared.members[1], of: shared, focus: true)
            #expect(manager.selectedTabId == docs.id)
            #expect(try view(of: shared.members[1], on: shared.host) === docs)
            #expect(titles(in: opening.groupID) == ["Website", "blog"])
            await tearDown(shared.host)
        }

        /// Without this, a local shell with the name of the host's workspace would stay.
        @Test func aSingleOneThatFailsLeavesNothing() async throws {
            let shared = try await shareThree()
            try breakTerminals(of: [shared.members[1]], on: shared.host)
            let before = manager.tabs.map(\.id)
            await #expect(throws: SurfaceCatalogError.self) { try await open(shared.members[1], of: shared, focus: true) }
            #expect(manager.tabs.map(\.id) == before)
            #expect(manager.selectedTabId == self.shared.id)

            // The user goes somewhere else meanwhile.
            hook.whileOpening(shared.members[1]) { manager.selectWorkspace(shared.members[2]) }
            await #expect(throws: SurfaceCatalogError.self) { try await open(shared.members[1], of: shared, focus: true) }
            #expect(manager.tabs.map(\.id) == before)
            #expect(manager.selectedTabId == shared.members[2].id)
            await tearDown(shared.host)
        }

        /// The request for the layout is canceled when the connection ends, and nobody closed anything here.
        @Test func aConnectionThatEndsDuringOpenIsSaid() async throws {
            let shared = try await shareThree()
            let before = manager.tabs.map(\.id)
            hook.whileOpening(shared.members[1]) { laptop.hosts.disconnect(shared.id) }
            let model = RemoteMacConnectModel(hosts: laptop.hosts)
            var opened = 0
            model.onOpened = { opened += 1 }
            bringToFront(window)
            await model.open(workspaceID: shared.members[1].id.uuidString, on: shared.id)
            #expect(model.notices.map(\.text) == ["This Mac is not connected right now."])
            #expect(opened == 0)
            #expect(manager.tabs.map(\.id) == before)
            await tearDown(shared.host)
        }

        @Test func aSelectionMadeDuringOpenStays() async throws {
            let shared = try await shareThree()
            let other = try addWorkspace("Other")
            hook.whileOpening(shared.members[1]) { manager.selectWorkspace(other) }
            try await open(shared.members[1], of: shared, focus: true)
            #expect(try view(of: shared.members[1], on: shared.host).customTitle == "docs")
            #expect(manager.selectedTabId == other.id)
            await tearDown(shared.host)
        }

        /// Open can wait for earlier work of the same host. What the user selects meanwhile stays, also when the
        /// workspace is open already.
        @Test(arguments: [true, false])
        func aSelectionMadeWhileOpenWaitsStays(isOpenAlready: Bool) async throws {
            let shared = try await shareThree()
            if isOpenAlready { try await open(shared.members[1], of: shared) }
            let gate = RemoteMacTestGate()
            await gate.hold()
            laptop.hosts.follower.turns.add(for: shared.id) { await gate.pass() }
            await gate.waitUntilReached()
            async let opening: Void = open(shared.members[1], of: shared, focus: true)
            // Everything up to the wait runs in one go.
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            manager.selectWorkspace(shared.members[2])
            await gate.release()
            try await opening
            #expect(views(of: shared.members[1], on: shared.host).count == 1)
            #expect(manager.selectedTabId == shared.members[2].id)
            await tearDown(shared.host)
        }

        @Test(arguments: [true, false])
        func openPutsAClosedOneBackIntoItsGroup(focus: Bool) async throws {
            let shared = try await shareThree()
            let opening = try await openGroup(shared)
            close(try view(of: shared.members[1], on: shared.host))
            close(try view(of: shared.members[2], on: shared.host))
            manager.selectWorkspace(self.shared.workspace)

            try await open(shared.members[1], of: shared, focus: focus)
            let docs = try view(of: shared.members[1], on: shared.host)
            #expect(titles(in: opening.groupID) == ["Website", "docs"])
            #expect(manager.selectedTabId == (focus ? docs.id : self.shared.id))
            // The other one stays closed.
            let follows = try #require(try localGroup(opening.groupID).follows)
            #expect(follows.opened == Set(shared.members.prefix(2).map(\.id.uuidString)))
            #expect(follows.dismissed == [shared.members[2].id.uuidString])
            await tearDown(shared.host)
        }

        /// Outside its group, it would be taken for one that the user put there.
        @Test func openWithoutACurrentListOpensNothing() async throws {
            let shared = try await shareThree()
            let opening = try await openGroup(shared)
            close(try view(of: shared.members[1], on: shared.host))
            laptop.hosts.disconnect(shared.id)
            fault.refuses.turnOn()
            await laptop.connect(shared.id)
            await laptop.wait { laptop.provider(shared.host)?.link.terminalList == .failed }
            let before = manager.tabs.map(\.id)
            await #expect(throws: DeviceLinkError.notConnected) { try await open(shared.members[1], of: shared) }
            #expect(manager.tabs.map(\.id) == before)

            fault.refuses.turnOff()
            try await open(shared.members[1], of: shared)
            #expect(titles(in: opening.groupID) == ["Website", "docs", "blog"])
            await tearDown(shared.host)
        }

        /// As before groups: a single workspace opens in no group, and an empty one gets a terminal.
        @Test func openWorksAsBeforeWithoutAFollowedGroup() async throws {
            let shared = try await share([try addWorkspace("Website"), try addWorkspace("empty", .cloudVMLoading)])
            let empty = shared.members[1]
            #expect(empty.panels.values.allSatisfy { !($0 is TerminalPanel) })
            try await open(empty, of: shared)
            #expect(empty.panels.values.filter { $0 is TerminalPanel }.count == 1)
            #expect(try view(of: empty, on: shared.host).groupId == nil)
            try await open(shared.members[0], of: shared, focus: true)
            let view = try view(of: shared.members[0], on: shared.host)
            #expect(view.groupId == nil)
            #expect(view.customTitle == "Website")
            #expect(manager.selectedTabId == view.id)
            #expect(manager.workspaceGroups.map(\.id) == [shared.group])
            await tearDown(shared.host)
        }

        // MARK: Where workspaces are open

        @Test func aWorkspaceIsWhereItsTabsAre() async throws {
            let shared = try await shareThree()
            for member in shared.members {
                try await open(member, of: shared)
            }
            let views = try shared.members.map { try view(of: $0, on: shared.host) }
            let ids = shared.members.map(\.id.uuidString)
            let machine = laptop.machine(shared.host)
            func record(_ group: String, opened: Set<String>) -> FollowedGroup {
                FollowedGroup(hostID: shared.id.hex, groupID: group, name: group, opened: opened)
            }
            func look(from group: UUID?, _ record: FollowedGroup) -> FollowedGroupView {
                let managers = AppDelegate.shared?.liveWorkspaceIdentityTabManagers() ?? []
                return FollowedGroupView(
                    of: group, following: record, in: manager, among: managers, machine: machine,
                    // The host has moved "docs" from group A to group B.
                    list: HostGroupList(group: HostGroupList.Group(name: "B"), workspaces: ids.map {
                        HostGroupList.Workspace(id: $0, groupID: $0 == ids[1] ? "B" : "A", hasTerminals: true)
                    }),
                    catalog: laptop.catalog
                )
            }
            let b = record("B", opened: [])
            #expect(look(from: nil, b) == FollowedGroupView(members: [], joinable: Set(ids)))

            // In another group that follows the host and is about to let it go.
            let groupA = try #require(manager.createWorkspaceGroup(
                name: "A", childWorkspaceIds: [views[0].id, views[1].id], selectAnchor: false
            ))
            #expect(look(from: nil, b) == FollowedGroupView(members: [], joinable: [ids[2]], elsewhere: [ids[0], ids[1]]))
            manager.setFollowedGroup(groupId: groupA, record("A", opened: [ids[0], ids[1]]))
            #expect(look(from: nil, b) == FollowedGroupView(
                members: [], joinable: [ids[2]], elsewhere: [ids[0]], releasing: [ids[1]]
            ))
            // The user put it there, or that group follows another Mac.
            manager.setFollowedGroup(groupId: groupA, record("A", opened: [ids[0]]))
            #expect(look(from: nil, b).releasing.isEmpty)
            manager.setFollowedGroup(groupId: groupA, FollowedGroup(
                hostID: String(repeating: "ab", count: 32), groupID: "A", name: "A", opened: Set(ids)
            ))
            #expect(look(from: nil, b).releasing.isEmpty)
            #expect(look(from: groupA, record("A", opened: [])).members == [ids[0], ids[1]])

            // In another window, also when that group is about to let it go.
            manager.setFollowedGroup(groupId: groupA, record("A", opened: [ids[0], ids[1]]))
            let (other, otherWindow) = try moveToAnotherWindow(views[2])
            #expect(look(from: nil, b).elsewhere == [ids[0], ids[2]])

            // A workspace with tabs of two of the host's workspaces stands for neither.
            _ = try await laptop.catalog.project(
                try #require(laptop.panes(of: shared.host).first { $0.remoteWorkspaceID == ids[2] }).resource,
                into: .workspace(id: views[1].id, placement: .tab), focus: false, reuseExisting: false
            )
            #expect(look(from: groupA, record("A", opened: [])) == FollowedGroupView(
                members: [ids[0]], elsewhere: [ids[1], ids[2]]
            ))
            // The host's own workspaces have the same terminals, but show nothing of the host.
            #expect(manager.hostViews(of: machine, in: laptop.catalog).map(\.workspace.id) == [views[0].id, views[1].id])
            close(views[2])
            other.tearDown()
            otherWindow.close()
            await tearDown(shared.host)
        }
    }
}
