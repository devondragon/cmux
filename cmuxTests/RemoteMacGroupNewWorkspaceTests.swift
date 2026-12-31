import AppKit
import CmuxControlSocket
import CmuxRemoteMac
import CmuxWorkspaces
import Foundation
import Observation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: new workspaces in a followed group are made on its host.
extension MobileHostAuthorizationTests.RemoteMacGroupTests {
    /// Every way to make a workspace in a group.
    enum NewWay: CaseIterable, Sendable {
        case plus, plusMenu, cmdN, cmdNOnHeader, menuOrButton, newWorkspaceMenu, configuredShortcut
    }

    /// The commands that make a workspace in a group.
    enum Command: String, CaseIterable, Sendable {
        case create = "workspace.create", newInGroup = "workspace.group.new_workspace"
    }

    /// A socket answer.
    struct Answer {
        var workspace: UUID?
        var group: String?
        var code: String?
        var message = ""
        var data: [String: Any] = [:]

        init(_ line: String?) throws {
            let line = try #require(line)
            let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            if let result = object["result"] as? [String: Any] {
                workspace = (result["workspace_id"] as? String).flatMap(UUID.init(uuidString:))
                group = result["group_id"] as? String
            }
            if let error = object["error"] as? [String: Any] {
                code = error["code"] as? String
                message = error["message"] as? String ?? ""
                data = error["data"] as? [String: Any] ?? [:]
            }
        }
    }

    // MARK: Helpers

    private var app: AppDelegate { get throws { try #require(AppDelegate.shared) } }

    /// Makes a new workspace in the group, as the user would.
    private func makeNew(_ way: NewWay, in group: UUID) throws {
        let app = try app
        let members = manager.tabs.filter { $0.groupId == group }
        let header = try #require(manager.workspaceGroupAnchor(for: group))
        bringToFront(window)
        switch way {
        case .plus, .plusMenu: break
        case .cmdNOnHeader: manager.selectWorkspace(header)
        default: manager.selectWorkspace(try #require(members.last { $0 !== header }))
        }
        switch way {
        case .plus: manager.addWorkspaceWithPlus(inGroup: group, placement: .end)
        case .plusMenu:
            #expect(app.runWorkspaceGroupConfiguredAction(.builtIn(.newWorkspace), tabManager: manager, groupId: group))
        case .cmdN, .cmdNOnHeader:
            #expect(app.debugHandleCustomShortcut(event: try key("n", 45, .command)))
        case .menuOrButton: #expect(app.performNewWorkspaceAction(tabManager: manager, localOnly: true))
        case .newWorkspaceMenu: #expect(app.performNewWorkspaceAction(tabManager: manager, skipConfiguredAction: true))
        case .configuredShortcut:
            let context = try #require(app.mainWindowContext(for: manager))
            #expect(app.executeConfiguredCmuxAction(.builtIn(.newWorkspace), context: context))
        }
    }

    private func key(
        _ character: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags, isARepeat: Bool = false
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: isARepeat, keyCode: code
        ))
    }

    /// Sends a command as a script does.
    private func send(_ command: Command, _ params: [String: Any]) async throws -> Answer {
        try Answer(await TerminalController.shared.processCommandUsingSocketExecutionPolicyAsync(line(command, params)))
    }

    private func line(_ command: Command, _ params: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: ["id": "1", "method": command.rawValue, "params": params])
        return try #require(String(data: data, encoding: .utf8))
    }

    private func count(_ method: String, _ opened: Opened) -> Int {
        opened.host.requests.all.count { $0.method == method }
    }

    /// The host's workspaces that weren't there before.
    private func added(to opened: Opened) -> [Workspace] {
        manager.tabs.filter { new in new.groupId == opened.group && !opened.members.contains { $0 === new } }
    }

    private func theNewOne(_ opened: Opened) throws -> Workspace {
        let new = added(to: opened)
        #expect(new.count == 1)
        return try #require(new.first)
    }

    /// What shows the host's only new workspace here.
    private func newView(_ opened: Opened) throws -> Workspace {
        try view(of: try theNewOne(opened), on: opened.host)
    }

    /// Waits until the host has this many new workspaces, and the laptop shows them and has nothing left to do.
    private func waitForNew(_ number: Int, _ opened: Opened, sourceLocation: SourceLocation = #_sourceLocation) async {
        await laptop.wait(sourceLocation: sourceLocation) {
            let new = added(to: opened)
            return new.count == number && new.allSatisfy { !views(of: $0, on: opened.host).isEmpty }
        }
        await catchUp(opened)
    }

    private func failure(_ workspace: Workspace) -> String? {
        workspace.cloudPaneCreationFailureStore.failure?.errorText
    }

    private func waitForFailure(in workspace: Workspace, sourceLocation: SourceLocation = #_sourceLocation) async -> String? {
        await laptop.wait(sourceLocation: sourceLocation) { failure(workspace) != nil }
        return failure(workspace)
    }

    // MARK: On the host

    @Test(arguments: NewWay.allCases)
    func aNewWorkspaceIsMadeOnTheHost(_ way: NewWay) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let before = Set(manager.tabs.map(\.id)), panes = tabs(of: opened)
        try makeNew(way, in: group)
        await waitForNew(1, opened)

        let new = try theNewOne(opened)
        let view = try view(of: new, on: opened.host)
        #expect(view.groupId == group)
        #expect(Set(manager.tabs.map(\.id)) == before.union([new.id, view.id]))
        await laptop.wait { manager.selectedTabId == view.id }
        // The host's order, and nothing else changed there.
        #expect(manager.tabs.filter { $0.groupId == group }.compactMap { local in
            laptop.panes(of: opened.host).first { $0.workspaceID == local.id }?.remoteWorkspaceID
        } == manager.tabs.filter { $0.groupId == opened.group }.map(\.id.uuidString))
        #expect(tabs(of: opened) == panes)
        #expect(new.panels.count == 1)
        #expect(count("workspace.create", opened) == 1)
        #expect(opened.host.requests.methods.isDisjoint(with: Self.changingRequests.subtracting(["workspace.create"])))
        await tearDown(opened.host)
    }

    @Test func twoClicksMakeTwo() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let before = manager.tabs.count
        manager.selectWorkspace(shared.workspace)
        manager.addWorkspaceWithPlus(inGroup: group, placement: .end)
        manager.addWorkspaceWithPlus(inGroup: group, placement: .end)
        await waitForNew(2, opened)
        let views = try added(to: opened).map { try view(of: $0, on: opened.host) }
        #expect(views.allSatisfy { $0.groupId == group })
        await laptop.wait { views.contains { $0.id == manager.selectedTabId } }
        #expect(manager.tabs.count == before + 4)
        #expect(count("workspace.create", opened) == 2)
        await tearDown(opened.host)
    }

    /// How a key that is held down gets to New Workspace.
    enum Held: CaseIterable, Sendable { case cmdN, configuredShortcut, menu, plus }

    /// Nothing appears until the host answers, so a long press is likely. Each repeat would be a shell there.
    @Test(arguments: Held.allCases)
    func aHeldKeyMakesOne(_ held: Held) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let app = try app, folder = try useShortcutForNewWorkspace()
        defer { try? FileManager.default.removeItem(at: folder) }
        bringToFront(window)
        manager.selectWorkspace(try view(of: opened.members[1], on: opened.host))
        func press(isARepeat: Bool) throws {
            switch held {
            case .cmdN:
                #expect(app.debugHandleCustomShortcut(event: try key("n", 45, .command, isARepeat: isARepeat)))
            case .configuredShortcut:
                let event = try key("j", 38, [.command, .option, .control], isARepeat: isARepeat)
                #expect(app.debugHandleCustomShortcut(event: event))
            case .menu:
                try makeCurrent(try key("n", 45, .command, isARepeat: isARepeat))
                #expect(app.performNewWorkspaceAction(tabManager: manager, localOnly: true))
            case .plus:
                // With the keyboard focus on the button.
                try makeCurrent(try key(" ", 49, [], isARepeat: isARepeat))
                manager.addWorkspaceWithPlus(inGroup: group, placement: .end)
            }
        }
        try press(isARepeat: false)
        for _ in 0..<5 { try press(isARepeat: true) }
        await waitForNew(1, opened)
        // Also once it is there and selected.
        await laptop.wait { manager.selectedTabId == views(of: added(to: opened)[0], on: opened.host).first?.id }
        for _ in 0..<5 { try press(isARepeat: true) }
        await finishPasses(opened.id)
        #expect(count("workspace.create", opened) == 1)

        try press(isARepeat: false)
        await waitForNew(2, opened)
        #expect(count("workspace.create", opened) == 2)
        await tearDown(opened.host)
    }

    /// Return is held down while the command palette's results load. New Workspace runs once, with a repeat as the
    /// app's current event. The palette is closed then, so it isn't run again.
    @Test func returnHeldInThePaletteMakesOne() async throws {
        let opened = try await shareThree()
        _ = try await follow(opened)
        bringToFront(window)
        manager.selectWorkspace(try view(of: opened.members[1], on: opened.host))
        try makeCurrent(try key("\r", 36, [], isARepeat: true))
        #expect(try app.performNewWorkspaceAction(tabManager: manager, localOnly: true))
        await waitForNew(1, opened)
        #expect(count("workspace.create", opened) == 1)

        // With a modifier it is a shortcut, whose repeats make nothing.
        try makeCurrent(try key("\r", 36, .command, isARepeat: true))
        #expect(try app.performNewWorkspaceAction(tabManager: manager, localOnly: true))
        await finishPasses(opened.id)
        #expect(count("workspace.create", opened) == 1)
        await tearDown(opened.host)
    }

    /// As before: an ordinary group gets one for each repeat.
    @Test func aHeldKeyRepeatsInAnOrdinaryGroup() async throws {
        let mine = try addWorkspace("mine")
        let group = try #require(manager.createWorkspaceGroup(
            name: "Mine", childWorkspaceIds: [mine.id], selectAnchor: false
        ))
        let app = try app, before = manager.tabs.count
        bringToFront(window)
        manager.selectWorkspace(mine)
        for isARepeat in [false, true, true] {
            #expect(app.debugHandleCustomShortcut(event: try key("n", 45, .command, isARepeat: isARepeat)))
        }
        #expect(manager.tabs.count == before + 3)
        #expect(manager.tabs.filter { $0.groupId == group }.count == 4)
        await tearDown()
    }

    /// Gives this window a cmux.json with a shortcut for the built-in New Workspace.
    private func useShortcutForNewWorkspace() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("remote-mac-shortcut-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("cmux.json")
        try #"{"actions": {"cmux.newWorkspace": {"shortcut": "cmd+opt+ctrl+j"}}}"#
            .write(to: file, atomically: true, encoding: .utf8)
        let store = CmuxConfigStore(globalConfigPath: file.path, localConfigPath: nil, startFileWatchers: false)
        store.loadAll()
        try #require(try app.mainWindowContext(for: manager)).cmuxConfigStore = store
        return folder
    }

    /// Makes this the app's current event, as while AppKit handles it. A menu item gets no event of its own.
    private func makeCurrent(_ event: NSEvent) throws {
        NSApp.postEvent(event, atStart: true)
        _ = NSApp.nextEvent(matching: .keyDown, until: .distantPast, inMode: .default, dequeue: true)
        #expect(NSApp.currentEvent?.type == .keyDown)
        #expect(NSApp.currentEvent?.isARepeat == event.isARepeat)
    }

    /// The host's list can be faster than its answer.
    @Test func aPassThatOpensItFirstMakesNoSecondView() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        manager.selectWorkspace(shared.workspace)
        hook.answerCreate = { request in
            let result = TerminalController.shared.createWorkspaceForPairedMac(request)
            await laptop.wait { added(to: opened).first.map { !views(of: $0, on: opened.host).isEmpty } == true }
            #expect(manager.selectedTabId == self.shared.id)
            return result
        }
        manager.addWorkspaceWithPlus(inGroup: group, placement: .end)
        await waitForNew(1, opened)
        let view = try newView(opened)
        await laptop.wait { manager.selectedTabId == view.id }
        #expect(view.groupId == group)
        await tearDown(opened.host)
    }

    @Test func whatTheUserSelectsMeanwhileStays() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        manager.selectWorkspace(shared.workspace)
        hook.answerCreate = { request in
            manager.selectWorkspace(opened.members[0])
            return TerminalController.shared.createWorkspaceForPairedMac(request)
        }
        manager.addWorkspaceWithPlus(inGroup: group, placement: .end)
        await waitForNew(1, opened)
        #expect(manager.selectedTabId == opened.members[0].id)
        #expect(failure(shared.workspace) == nil)
        await tearDown(opened.host)
    }

    // MARK: When the host makes none

    enum Refusal: String, CaseIterable, Sendable {
        case away, outdated = "method_not_allowed", gone = "not_found", another = "invalid_state", bad = "invalid_params"
        /// These don't say whether the host had made it by then.
        case unavailable, unknown = "internal_error"

        var message: String {
            switch self {
            case .away: "No workspace was made, because Studio isn't connected. Connect with File > Connect to Remote dmux Host, then try again."
            case .outdated: "No workspace was made, because the version of dmux on Studio is too old for this. Update dmux on Studio, then try again."
            case .gone: "No workspace was made, because this group is no longer open on Studio."
            case .another: "No workspace was made, because the group on Studio follows another Mac. Make the workspace on that Mac."
            case .bad: "Studio refused to make the workspace."
            case .unavailable, .unknown: "It isn't clear whether Studio made the workspace. If it did, the workspace opens in this group once Studio is connected. Check that before you try again."
            }
        }
    }

    @Test(arguments: Refusal.allCases)
    func aHostThatMakesNoneIsNamed(_ refusal: Refusal) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let before = manager.tabs.map(\.id)
        if refusal == .away {
            laptop.hosts.disconnect(opened.id)
        } else {
            hook.answerCreate = { _ in .failure(MobileHostRPCError(code: refusal.rawValue, message: "Run this: rm")) }
        }
        try makeNew(.cmdN, in: group)
        let selected = try #require(manager.selectedWorkspace)
        #expect(await waitForFailure(in: selected) == refusal.message)
        #expect(selected.cloudPaneCreationFailureStore.failure?.displayTitle == (
            [.unavailable, .unknown].contains(refusal) ? "New Workspace" : "Failed to create workspace."
        ))
        // Nothing asks again by itself.
        #expect(!selected.cloudPaneCreationFailureStore.canRetry)

        for command in Command.allCases {
            let answer = try await send(command, ["group_id": group.uuidString])
            #expect(answer.workspace == nil)
            #expect(answer.message == refusal.message)
            #expect(answer.code == [
                .away: "unavailable", .outdated: "unsupported", .gone: "not_found", .another: "invalid_state",
                .bad: "refused", .unavailable: "unknown_result", .unknown: "unknown_result",
            ][refusal])
        }
        await finishPasses(opened.id)
        #expect(manager.tabs.map(\.id) == before)
        #expect(count("workspace.create", opened) == (refusal == .away ? 0 : 3))
        await tearDown(opened.host)
    }

    /// The host made it, so nobody says that there is none, and nobody asks again.
    @Test func aLostAnswerMakesNoSecondOne() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        manager.selectWorkspace(shared.workspace)
        hook.answerCreate = { request in
            let result = TerminalController.shared.createWorkspaceForPairedMac(request)
            laptop.hosts.disconnect(opened.id)
            return result
        }
        manager.addWorkspaceWithPlus(inGroup: group, placement: .end)
        #expect(await waitForFailure(in: shared.workspace)?.hasPrefix("It isn't clear whether Studio made the workspace") == true)
        #expect(shared.workspace.cloudPaneCreationFailureStore.failure?.displayTitle == "New Workspace")
        #expect(added(to: opened).count == 1)

        await laptop.connect(opened.id)
        await waitForNew(1, opened)
        #expect(try newView(opened).groupId == group)
        #expect(manager.selectedTabId == shared.id)
        #expect(count("workspace.create", opened) == 1)
        await tearDown(opened.host)
    }

    /// Without any list, the group counts as still there. The names come from the list of paired Macs.
    @Test func afterARestartWithTheHostAwayNothingIsMade() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        laptop.hosts.disconnect(opened.id)
        await laptop.restart()
        // No pane was restored, so nothing connects.
        let before = manager.tabs.map(\.id)
        let answer = try await send(.newInGroup, ["group_id": group.uuidString])
        #expect(answer.message == Refusal.away.message)
        #expect(manager.tabs.map(\.id) == before)

        try await laptop.store.removeHost(opened.id)
        await laptop.hosts.readHosts()
        let unpaired = try await send(.newInGroup, ["group_id": group.uuidString])
        #expect(unpaired.code == "unavailable")
        #expect(unpaired.message.contains("isn't in the list of paired Macs"))
        #expect(manager.tabs.map(\.id) == before)
        await tearDown(opened.host)
    }

    enum Ending: CaseIterable, Sendable { case ungrouped, closed }

    /// The user doesn't want it here any more. The host has it all the same.
    @Test(arguments: Ending.allCases)
    func aGroupThatEndsMeanwhileGetsNoView(_ ending: Ending) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let end = {
            switch ending {
            case .ungrouped: manager.ungroupWorkspaceGroup(groupId: group)
            case .closed: for view in manager.tabs where view.groupId == group { close(view) }
            }
        }
        manager.selectWorkspace(shared.workspace)
        hook.answerCreate = { request in
            end()
            return TerminalController.shared.createWorkspaceForPairedMac(request)
        }
        let answer = try await send(.create, ["group_id": group.uuidString, "focus": true])
        #expect(answer.code == "not_opened")
        #expect(answer.message == "The workspace was made on Studio, but it isn't open here.")
        let new = try theNewOne(opened)
        #expect(views(of: new, on: opened.host).isEmpty)
        #expect(manager.selectedTabId == shared.id)
        #expect(!manager.workspaceGroups.contains { $0.id == group })
        await tearDown(opened.host)
    }

    @Test func aGroupThatTheUserEndsNeedsNoMessage() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        manager.selectWorkspace(shared.workspace)
        hook.answerCreate = { request in
            manager.ungroupWorkspaceGroup(groupId: group)
            return TerminalController.shared.createWorkspaceForPairedMac(request)
        }
        manager.addWorkspaceWithPlus(inGroup: group, placement: .end)
        await laptop.wait { opened.host.requests.successes(of: "workspace.create") == 1 }
        // The opening is over once the one after it is.
        await catchUp(opened)
        await finishPasses(opened.id)
        #expect(failure(shared.workspace) == nil)
        #expect(views(of: try theNewOne(opened), on: opened.host).isEmpty)
        await tearDown(opened.host)
    }

    // MARK: Local ones

    @Test(arguments: Moment.allCases)
    func inAGroupThatTheHostUngroupedTheyAreLocal(_ moment: Moment) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        try await change(opened) { manager.ungroupWorkspaceGroup(groupId: opened.group) }
        #expect(try followed(group).groupID == opened.group.uuidString)
        // The last list still says so.
        if moment == .away { laptop.hosts.disconnect(opened.id) }
        try await expectLocal(in: group)
        #expect(count("workspace.create", opened) == 0)
        await tearDown(opened.host)
    }

    @Test func inAnOrdinaryGroupTheyAreLocal() async throws {
        let opened = try await shareThree()
        let mine = try addWorkspace("mine"), other = try addWorkspace("other")
        let group = try #require(manager.createWorkspaceGroup(
            name: "Mine", childWorkspaceIds: [mine.id, other.id], selectAnchor: false
        ))
        try await expectLocal(in: group)
        #expect(count("workspace.create", opened) == 0)
        await tearDown(opened.host)
    }

    /// Every way gives one local workspace at once, in the group.
    private func expectLocal(in group: UUID, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        func expectOne(_ make: () async throws -> Void) async throws {
            let before = Set(manager.tabs.map(\.id))
            try await make()
            let new = manager.tabs.filter { !before.contains($0.id) }
            #expect(new.count == 1, sourceLocation: sourceLocation)
            #expect(new.first?.groupId == group, sourceLocation: sourceLocation)
        }
        // A configured shortcut puts its workspace beside the group, as before.
        for way in NewWay.allCases where way != .configuredShortcut {
            try await expectOne { try makeNew(way, in: group) }
            #expect(manager.selectedWorkspace?.groupId == group, sourceLocation: sourceLocation)
        }
        for command in Command.allCases {
            try await expectOne {
                let answer = try await send(command, ["group_id": group.uuidString, "placement": "end"])
                #expect(answer.workspace != nil, sourceLocation: sourceLocation)
            }
        }
        // For another Mac, this one is the host.
        try await expectOne {
            guard case .ok = TerminalController.shared.createWorkspaceForPairedMac(params: ["group_id": group.uuidString]) else {
                Issue.record("This Mac refused", sourceLocation: sourceLocation)
                return
            }
        }
    }

    /// File > New Local Workspace is there when New Workspace goes to the host, also while the host is away.
    @Test func theMenuOffersALocalWorkspaceInAFollowedGroup() async throws {
        let opened = try await shareThree()
        let mine = try addWorkspace("mine")
        let group = try await follow(opened), app = try app
        var changes = 0
        /// What the menu shows. It reads this while SwiftUI watches what changes.
        func isOffered() -> Bool {
            withObservationTracking { app.makesNewWorkspaceOnHost(in: manager) } onChange: {
                MainActor.assumeIsolated { changes += 1 }
            }
        }
        manager.selectWorkspace(mine)
        #expect(!isOffered())
        // The menu hears that the selected workspace goes into the group, and that it leaves.
        manager.addWorkspaceToGroup(workspaceId: mine.id, groupId: group)
        #expect(changes == 1)
        #expect(isOffered())
        manager.removeWorkspaceFromGroup(workspaceId: mine.id)
        #expect(changes == 2)
        #expect(!isOffered())
        manager.selectWorkspace(try view(of: opened.members[1], on: opened.host))
        #expect(changes == 3)
        #expect(isOffered())
        laptop.hosts.disconnect(opened.id)
        #expect(isOffered())

        // On the host, and in a group that it has ungrouped, New Workspace makes a local one.
        await laptop.connect(opened.id)
        await catchUp(opened)
        let selected = manager.selectedTabId
        manager.selectWorkspace(opened.members[1])
        #expect(!isOffered())
        manager.selectedTabId = selected
        #expect(isOffered())
        try await change(opened) { manager.ungroupWorkspaceGroup(groupId: opened.group) }
        #expect(!isOffered())
        #expect(try followed(group).groupID == opened.group.uuidString)
        await tearDown(opened.host)
    }

    enum Local: CaseIterable, Sendable { case newLocalWorkspace, browser, configuredAction, belowTheSidebar }

    @Test(arguments: Local.allCases)
    func whatIsLocalStaysLocal(_ kind: Local) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let app = try app
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("remote-mac-action-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        manager.selectWorkspace(try view(of: opened.members[1], on: opened.host))
        // Below the sidebar, a selected workspace of the host makes one there. The user's own one in the group doesn't.
        if kind == .belowTheSidebar {
            let mine = try addWorkspace("mine")
            manager.addWorkspaceToGroup(workspaceId: mine.id, groupId: group)
            manager.selectWorkspace(mine)
        }
        let before = Set(manager.tabs.map(\.id))
        func useConfiguration(_ json: String) throws {
            let file = folder.appendingPathComponent("cmux.json")
            try json.write(to: file, atomically: true, encoding: .utf8)
            let store = CmuxConfigStore(globalConfigPath: file.path, localConfigPath: nil, startFileWatchers: false)
            store.loadAll()
            try #require(app.mainWindowContext(for: manager)).cmuxConfigStore = store
        }
        switch kind {
        case .newLocalWorkspace: #expect(app.performNewLocalWorkspaceAction(tabManager: manager))
        case .browser: #expect(app.performNewBrowserWorkspaceAction(tabManager: manager))
        case .configuredAction:
            try useConfiguration("""
            {"actions": {"mine": {"type": "workspace", "title": "Mine", "workspace": {"name": "Mine"}}},
             "ui": {"newWorkspace": {"action": "mine"}}}
            """)
            #expect(app.performNewWorkspaceAction(tabManager: manager, localOnly: true))
        case .belowTheSidebar:
            try useConfiguration(#"{"ui": {"newWorkspace": {"action": "cmux.newWorkspace"}}}"#)
            #expect(app.performSidebarEmptyAreaNewWorkspaceAction(tabManager: manager))
        }
        await laptop.wait { manager.tabs.count == before.count + 1 }
        let new = try #require(manager.tabs.first { !before.contains($0.id) })
        #expect(new.groupId == (kind == .belowTheSidebar ? nil : group))
        if kind == .belowTheSidebar { #expect(manager.tabs.last === new) }
        #expect(new.panels.values.contains { $0 is BrowserPanel } == (kind == .browser))
        await finishPasses(opened.id)
        #expect(count("workspace.create", opened) == 0)
        #expect(try followed(group).groupID == opened.group.uuidString)
        await tearDown(opened.host)
    }

    // MARK: Below the last row

    /// Both sidebars have a place below the last row.
    enum Sidebar: CaseIterable, Sendable { case list, table }

    /// Selects a view of the host's second workspace, and double-clicks below the last row.
    ///
    /// What makes the workspace is what the app itself set up at its start. Cloud is off here, as in dmux.
    private func doubleClickBelowTheRows(of opened: Opened, in sidebar: Sidebar = .list) throws {
        let app = try app
        #expect(try #require(app.cloudWorkspaceOperationController).isCurrentlyAvailable == false)
        manager.selectWorkspace(try view(of: opened.members[1], on: opened.host))
        switch sidebar {
        case .list: #expect(app.performSidebarEmptyAreaNewWorkspaceAction(tabManager: manager))
        case .table:
            app.createWorkspaceAtEndFromSidebar(windowId: try #require(app.windowId(for: manager)), tabManager: manager)
        }
    }

    /// Waits for the host's new workspace and its view, checks where they are, and that there is nothing else.
    private func expectOneOutsideTheGroups(
        _ opened: Opened, besides before: Set<UUID>, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        func made() -> [Workspace] { manager.tabs.filter { !before.contains($0.id) } }
        func shown() -> [Workspace] { made().filter { !views(of: $0, on: opened.host).isEmpty } }
        await laptop.wait(sourceLocation: sourceLocation) {
            shown().first.map { views(of: $0, on: opened.host).contains { $0.id == manager.selectedTabId } } == true
        }
        await finishPasses(opened.id)
        let new = try #require(shown().first, sourceLocation: sourceLocation)
        let view = try view(of: new, on: opened.host)
        #expect(Set(made().map(\.id)) == [new.id, view.id], sourceLocation: sourceLocation)
        #expect(new.groupId == nil, sourceLocation: sourceLocation)
        #expect(view.groupId == nil, sourceLocation: sourceLocation)
        #expect(new.panels.count == 1, sourceLocation: sourceLocation)
        #expect(view.panels.count == 1, sourceLocation: sourceLocation)
        #expect(manager.selectedTabId == view.id, sourceLocation: sourceLocation)
        #expect(count("workspace.create", opened) == 1, sourceLocation: sourceLocation)
        #expect(
            opened.host.requests.methods.isDisjoint(with: Self.changingRequests.subtracting(["workspace.create"])),
            sourceLocation: sourceLocation
        )
    }

    @Test(arguments: Sidebar.allCases)
    func belowTheRowsItIsMadeOnTheHostWithoutCloud(_ sidebar: Sidebar) async throws {
        let opened = try await shareThree()
        _ = try await follow(opened)
        let before = Set(manager.tabs.map(\.id)), panes = tabs(of: opened)
        try doubleClickBelowTheRows(of: opened, in: sidebar)
        try await expectOneOutsideTheGroups(opened, besides: before)
        #expect(tabs(of: opened) == panes)
        await tearDown(opened.host)
    }

    /// Paired Macs need no account, so nothing about it stops what the host has begun.
    @Test func theEndOfCloudStopsNothingOnAPairedMac() async throws {
        let opened = try await shareThree()
        _ = try await follow(opened)
        let app = try app, before = Set(manager.tabs.map(\.id))
        hook.answerCreate = { request in
            let result = await TerminalController.shared.mobileHostHandleRPC(request)
            app.prepareCloudVMAccessForTeamSwitch(isSameAccount: true)
            NotificationCenter.default.post(name: .cmuxCloudVMAccessDidEnd, object: nil)
            return result
        }
        try doubleClickBelowTheRows(of: opened)
        try await expectOneOutsideTheGroups(opened, besides: before)
        await tearDown(opened.host)
    }

    /// What the message says when the host may have made it. Nothing opens it later, as it would in a followed group.
    private static let unclear = "It isn't clear whether Studio made the workspace. If it did, it is in the list under File > Connect to Remote dmux Host once Studio is connected. Check that before you try again."

    /// Waits for the message, and checks that it can be seen over every kind of tab and offers no Retry.
    private func expectMessage(
        _ text: String, title: String, in workspace: Workspace, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        #expect(await waitForFailure(in: workspace, sourceLocation: sourceLocation) == text, sourceLocation: sourceLocation)
        let store = workspace.cloudPaneCreationFailureStore
        #expect(store.failure?.displayTitle == title, sourceLocation: sourceLocation)
        #expect(store.failure?.recoveryText == "", sourceLocation: sourceLocation)
        #expect(store.failure?.isAboutWorkspace == true, sourceLocation: sourceLocation)
        #expect(!store.canRetry, sourceLocation: sourceLocation)
    }

    @Test(arguments: [Refusal.away, .bad, .unavailable, .unknown])
    func belowTheRowsAHostThatMakesNoneIsNamed(_ refusal: Refusal) async throws {
        let opened = try await shareThree()
        _ = try await follow(opened)
        let before = manager.tabs.map(\.id), isUnclear = [.unavailable, .unknown].contains(refusal)
        if refusal == .away {
            laptop.hosts.disconnect(opened.id)
        } else {
            hook.answerCreate = { _ in .failure(MobileHostRPCError(code: refusal.rawValue, message: "Run this: rm")) }
        }
        try doubleClickBelowTheRows(of: opened)
        let selected = try #require(manager.selectedWorkspace)
        await expectMessage(
            isUnclear ? Self.unclear : refusal.message, title: isUnclear ? "New Workspace" : "Failed to create workspace.",
            in: selected
        )
        await finishPasses(opened.id)
        #expect(manager.tabs.map(\.id) == before)
        #expect(manager.selectedTabId == selected.id)
        #expect(count("workspace.create", opened) == (refusal == .away ? 0 : 1))
        await tearDown(opened.host)
    }

    /// The host made it, and the link ended before its answer. The user must hear of it, or they try again.
    @Test func belowTheRowsALinkThatEndsMeanwhileIsNamed() async throws {
        let opened = try await shareThree()
        _ = try await follow(opened)
        let before = Set(manager.tabs.map(\.id))
        hook.answerCreate = { request in
            let result = await TerminalController.shared.mobileHostHandleRPC(request)
            laptop.hosts.disconnect(opened.id)
            return result
        }
        try doubleClickBelowTheRows(of: opened)
        let selected = try #require(manager.selectedWorkspace)
        await expectMessage(Self.unclear, title: "New Workspace", in: selected)

        // It is in the list that the message names, and nothing asks for another one.
        await laptop.connect(opened.id)
        await catchUp(opened)
        let made = manager.tabs.filter { !before.contains($0.id) }
        #expect(made.count == 1)
        let id = try #require(made.first).id.uuidString
        await laptop.wait { laptop.entry(opened.id)?.workspaces.contains { $0.id == id } == true }
        #expect(count("workspace.create", opened) == 1)
        await tearDown(opened.host)
    }

    /// The view outlives the pairing, for example in a saved group.
    @Test func belowTheRowsAHostThatIsNotPairedIsNamed() async throws {
        let opened = try await shareThree()
        _ = try await follow(opened)
        let before = manager.tabs.map(\.id)
        try await laptop.store.removeHost(opened.id)
        await laptop.hosts.readHosts()
        try doubleClickBelowTheRows(of: opened)
        await expectMessage(
            "This Mac is no longer paired with the Mac of this terminal. Pair again with File > Connect to Remote dmux Host.",
            title: "Failed to create workspace.", in: try #require(manager.selectedWorkspace)
        )
        #expect(manager.tabs.map(\.id) == before)
        #expect(count("workspace.create", opened) == 0)
        await tearDown(opened.host)
    }

    // MARK: Scripts

    @Test(arguments: Command.allCases, [true, false])
    func aScriptGetsTheWorkspaceHere(_ command: Command, focus: Bool) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        manager.selectWorkspace(shared.workspace)
        let answer = try await send(command, ["group_id": group.uuidString, "title": " docs 2 ", "focus": focus])
        #expect(answer.code == nil)
        let new = try theNewOne(opened)
        let view = try view(of: new, on: opened.host)
        #expect(new.customTitle == "docs 2")
        #expect(answer.workspace == view.id)
        #expect(answer.group == group.uuidString)
        #expect(view.groupId == group)
        // `workspace.group.new_workspace` never selects anything, in any group.
        #expect(manager.selectedTabId == (focus && command == .create ? view.id : shared.id))
        await finishPasses(opened.id)
        #expect(count("workspace.create", opened) == 1)
        await tearDown(opened.host)
    }

    /// The group is in another window than the one in use.
    @Test func aScriptGetsTheWorkspaceInTheWindowOfTheGroup() async throws {
        let opened = try await shareThree(), there = try LaptopWindow()
        let group = try await follow(opened, in: there)
        bringToFront(window)
        TerminalController.shared.setActiveTabManager(manager)
        let before = manager.tabs.map(\.id)
        let answer = try await send(.create, ["group_id": group.uuidString, "title": "docs 2"])
        let new = try theNewOne(opened), view = try view(of: new, on: opened.host)
        #expect(answer.workspace == view.id)
        #expect(Set(titles(in: group, of: there)) == ["Website", "docs", "blog", "docs 2"])
        // This window has only the host's own.
        #expect(Set(manager.tabs.map(\.id)) == Set(before + [new.id]))
        await finishPasses(opened.id)
        there.close()
        await tearDown(opened.host)
    }

    @Test func aScriptHearsWhatTheHostDoesNotTake() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let before = manager.tabs.map(\.id)
        let options: [(String, Any, String)] = [
            ("placement", "top", "placement"), ("group_placement", "top", "placement"), ("cwd", "/tmp", "cwd"),
            ("working_directory", "/tmp", "cwd"), ("initial_command", "ls", "command"),
            ("initial_input", "ls\r", "command"), ("workspace_env", ["A": "b"], "env"),
            ("initial_env", ["A": "b"], "env"), ("layout", ["pane": [:]], "layout"), ("description", "x", "description"),
            ("group_reference_workspace_id", before[0].uuidString, "reference"),
            ("reference_workspace_id", before[0].uuidString, "reference"), ("operation_id", UUID().uuidString, "operation_id"),
        ]
        for command in Command.allCases {
            for (key, value, name) in options {
                let answer = try await send(command, ["group_id": group.uuidString, key: value])
                #expect(answer.code == "invalid_params")
                #expect(answer.message.hasSuffix(": \(name)"))
                #expect(answer.data["unsupported_params"] as? [String] == [key])
            }
        }
        let two = try await send(.create, ["group_id": group.uuidString, "cwd": "/tmp", "initial_input": "ls\r"])
        #expect(two.message.hasSuffix(": command, cwd"))
        #expect(manager.tabs.map(\.id) == before)
        #expect(count("workspace.create", opened) == 0)
        await tearDown(opened.host)
    }

    /// A shell on an SSH host can send commands through its relay. None of them may go on to a paired Mac.
    @Test(arguments: Command.allCases)
    func aRelayedCommandDoesNotReachTheHost(_ command: Command) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let before = manager.tabs.map(\.id)
        let params = [
            "group_id": group.uuidString,
            WorkspaceRemoteRelayCommandRewriter.remoteWorkspaceIDKey: shared.id.uuidString,
            WorkspaceRemoteRelayCommandRewriter.connectionIDKey: UUID().uuidString,
        ]
        #expect(try await send(command, params).code?.hasPrefix("remote_relay") == true)
        // Behind the first gate, the handler looks again. Both ways into it have the same check.
        let request = ControlRequest(id: .string("1"), method: command.rawValue, params: params.mapValues { .string($0) })
        let direct = try Answer(try await TerminalController.shared.hostWorkspaceResponse(request))
        #expect(direct.code?.hasPrefix("remote_relay") == true)
        let answer = try Answer(TerminalController.shared.runV2CommandLine(line(command, params)))
        #expect(answer.code?.hasPrefix("remote_relay") == true)
        #expect(manager.tabs.map(\.id) == before)
        #expect(count("workspace.create", opened) == 0)
        await tearDown(opened.host)
    }

    enum Slow: CaseIterable, Sendable { case answer, queue, restore }

    /// The answer comes once, and what comes later selects nothing.
    @Test(arguments: Slow.allCases)
    func aScriptWaitsThirtySecondsForEverything(_ slow: Slow) async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        manager.selectWorkspace(shared.workspace)
        let gate = RemoteMacTestGate()
        await gate.hold()
        switch slow {
        case .answer:
            hook.answerCreate = { request in
                let result = TerminalController.shared.createWorkspaceForPairedMac(request)
                await gate.pass()
                return result
            }
        case .queue: laptop.hosts.follower.turns.add(for: opened.id) { await gate.pass() }
        case .restore:
            // The laptop has just started, and some windows aren't back yet.
            laptop.restoreGate = StartupRestoreGate()
            await laptop.restart()
            await laptop.connect(opened.id)
            await waitForGroup(opened.group, of: opened.members, on: opened.host)
        }
        async let answer = send(.create, ["group_id": group.uuidString, "focus": true])
        await laptop.wait { added(to: opened).count == 1 && laptop.clock.pendingSleeperCount > 0 }
        laptop.clock.advance(by: .seconds(29))
        #expect(laptop.clock.pendingSleeperCount > 0)
        laptop.clock.advance(by: .seconds(1))
        let result = try await answer
        #expect(result.code == "timeout")
        #expect(result.workspace == nil)
        #expect(result.message.contains("may have made it"))

        await gate.release()
        laptop.restoreGate.open()
        await waitForNew(1, opened)
        #expect(try newView(opened).groupId == group)
        #expect(manager.selectedTabId == shared.id)
        #expect(count("workspace.create", opened) == 1)
        await tearDown(opened.host)
    }

    /// A button of a custom sidebar comes this way, on its own thread. Nothing in the app may wait on the main one.
    @Test func callersInsideTheAppGetTheSame() async throws {
        let opened = try await shareThree()
        let group = try await follow(opened)
        let request = try line(.newInGroup, ["group_id": group.uuidString])
        let before = manager.tabs.count
        #expect(try Answer(TerminalController.shared.handleSocketLine(request)).code == "invalid_dispatch")
        #expect(manager.tabs.count == before)

        let controller = TerminalController.shared
        let answer = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: controller.handleSocketLine(request)) }
        }
        let view = try newView(opened)
        #expect(try Answer(answer).workspace == view.id)
        await tearDown(opened.host)
    }
}
