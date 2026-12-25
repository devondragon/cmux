import AppKit
import CmuxControlSocket
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The two requests that close a group's workspaces: `workspace.group.delete`,
/// which the CLI sends, and the `delete` group action, which the iPhone app sends.
@MainActor
@Suite(.serialized, .exclusiveAppContext, .cleansRecentlyClosed, .timeLimit(.minutes(2)))
final class SavedWorkspaceGroupDeleteRouteTests {
    enum Route: CaseIterable, Sendable {
        case method, action

        var refusal: String {
            switch self {
            case .method: "This group is saved. Deleting it deletes the saved copy too. Retry with --force."
            case .action: "This group is saved. Deleting it deletes the saved copy too. Delete it on your Mac, or retry with force set to true."
            }
        }
    }

    enum CopyState: CaseIterable, Sendable { case none, ignored }

    private struct Reply {
        var code: String?
        var message: String?
        var closedCount: Int?
        var operation: String?
    }

    private let app: AppDelegate
    private let manager = TabManager(autoWelcomeIfNeeded: false)
    private let windowId: UUID
    private var savedIds: [UUID] = []

    private var controller: SavedWorkspaceGroupController { app.savedWorkspaceGroupController }

    init() throws {
        app = try #require(AppDelegate.shared)
        windowId = app.registerMainWindowContextForTesting(tabManager: manager)
    }

    @Test(arguments: Route.allCases, ["", #","force":false"#, #","force":null"#])
    func savedGroupNeedsForce(route: Route, force: String) async throws {
        defer { tearDown() }
        let id = try await makeGroup(isSaved: true)
        let tabs = manager.tabs.map(\.id)

        let reply = try await delete(id, route, force)

        #expect(reply.code == "confirmation_required")
        #expect(reply.message == route.refusal)
        #expect(manager.tabs.map(\.id) == tabs)
        #expect(manager.workspaceGroups.map(\.id) == [id])
        #expect(await controller.isSaved(id: id))
    }

    @Test(arguments: Route.allCases)
    func forceDeletesTheCopyToo(route: Route) async throws {
        defer { tearDown() }
        let id = try await makeGroup(isSaved: true)

        let reply = try await delete(id, route, #","force":true"#)

        #expect(reply.code == nil)
        if route == .method { #expect(reply.closedCount == 2) }
        // The reply does not wait for the copy.
        #expect(manager.workspaceGroups.isEmpty)
        #expect(manager.tabs.count == 1)
        #expect(await controller.saver.queue.waitForAll(within: .seconds(30)))
        #expect(await !controller.isSaved(id: id))
    }

    @Test(arguments: Route.allCases, CopyState.allCases)
    func groupThatIsNotSavedNeedsNoForce(route: Route, copy: CopyState) async throws {
        defer { tearDown() }
        let id = try await makeGroup(isSaved: copy == .ignored)
        if copy == .ignored { manager.workspaceGroups[0].ignoresSavedCopy = true }

        let reply = try await delete(id, route)

        #expect(reply.code == nil)
        #expect(manager.workspaceGroups.isEmpty)
        #expect(manager.tabs.count == 1)
        #expect(await controller.saver.queue.waitForAll(within: .seconds(30)))
        #expect(await controller.isSaved(id: id) == (copy == .ignored))
    }

    @Test(arguments: Route.allCases, [#""true""#, "1"])
    func forceMustBeABoolean(route: Route, value: String) async throws {
        defer { tearDown() }
        let id = try await makeGroup(isSaved: false)

        let reply = try await delete(id, route, #","force":\#(value)"#)

        #expect(reply.code == "invalid_params")
        #expect(reply.message == "force must be true or false")
        #expect(manager.workspaceGroups.map(\.id) == [id])
        #expect(manager.tabs.count == 3)
    }

    @Test(arguments: Route.allCases)
    func groupThatAnotherActionHasIsInProgress(route: Route) async throws {
        defer { tearDown() }
        let id = try await makeGroup(isSaved: true)
        controller.saver.groupsInProgress.insert(id)
        defer { controller.saver.groupsInProgress.remove(id) }

        let reply = try await delete(id, route, #","force":true"#)

        #expect(reply.code == "in_progress")
        #expect(reply.message == SavedWorkspaceGroupMessage.inProgressText)
        #expect(manager.workspaceGroups.map(\.id) == [id])
        #expect(manager.tabs.count == 3)
        #expect(await controller.isSaved(id: id))
    }

    @Test(arguments: Route.allCases)
    func pinnedEmptyGroupIsProtectedToo(route: Route) async throws {
        defer { tearDown() }
        let id = try await makeGroup(isSaved: true)
        manager.setWorkspaceGroupPinned(groupId: id, isPinned: true)
        for member in manager.tabs.filter({ $0.groupId == id }) { manager.closeWorkspace(member, recordHistory: false) }
        try #require(manager.workspaceGroups.first?.isEmpty == true)

        #expect(try await delete(id, route).code == "confirmation_required")
        #expect(manager.workspaceGroups.map(\.id) == [id])

        #expect(try await delete(id, route, #","force":true"#).code == nil)
        #expect(manager.workspaceGroups.isEmpty)
        #expect(await controller.saver.queue.waitForAll(within: .seconds(30)))
        #expect(await !controller.isSaved(id: id))
    }

    /// `force` answers only the question about the copy.
    @Test func actionStillKeepsTheLastWorkspacesOfAWindow() async throws {
        defer { tearDown() }
        let id = try await makeGroup(isSaved: true)
        manager.closeWorkspace(manager.tabs[0], recordHistory: false)
        try #require(manager.tabs.allSatisfy { $0.groupId == id })

        #expect(try await delete(id, .action, #","force":true"#).code == "invalid_request")
        #expect(manager.workspaceGroups.map(\.id) == [id])
        #expect(await controller.isSaved(id: id))
    }

    @Test func withoutCloseWorkspacesTheGroupIsUngroupedAndStaysSaved() async throws {
        defer { tearDown() }
        let id = try await makeGroup(isSaved: true)

        let reply = try await send(#"{"group_id":"\#(id.uuidString)","window_id":"\#(windowId.uuidString)"}"#)

        #expect(reply.code == nil)
        #expect(reply.operation == "dissolved")
        #expect(manager.workspaceGroups.isEmpty)
        #expect(manager.tabs.count == 3)
        #expect(await controller.saver.queue.waitForAll(within: .seconds(30)))
        #expect(await controller.isSaved(id: id))
    }

    /// The message is a sheet, or nothing if the window has a sheet already. An
    /// alert without a window would stop the main queue until someone clicks.
    @Test(arguments: Route.allCases, [false, true])
    func copyThatIsLeftNeverStopsTheApp(route: Route, windowHasASheet: Bool) async throws {
        let window = SheetWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 320),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        app.unregisterMainWindowContextForTesting(windowId: windowId)
        app.registerMainWindowContextForTesting(windowId: windowId, tabManager: manager, window: window)
        window.orderFront(nil)
        let alerts = AppModalAlerts()
        var folder: URL?
        defer {
            alerts.stop()
            if let folder { try? setMode(0o700, of: folder) }
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            tearDown()
            window.close()
        }
        let id = try await makeGroup(isSaved: true)
        let earlierSheet = windowHasASheet ? NSWindow() : nil
        earlierSheet?.isReleasedWhenClosed = false
        if let earlierSheet { window.beginSheet(earlierSheet, completionHandler: nil) }
        folder = try copyFolder(of: id)
        try setMode(0o500, of: #require(folder))
        // The app asks for the sheet right before it shows the message, or decides not to.
        // AppKit can ask too, but the group is in progress until then.
        let decisions = AsyncStream.makeStream(of: Void.self)
        window.willReturnSheet = { [manager, saver = controller.saver] in
            guard manager.workspaceGroups.isEmpty, !saver.groupsInProgress.contains(id) else { return }
            decisions.continuation.yield()
        }

        let reply = try await delete(id, route, #","force":true"#)

        #expect(reply.code == nil)
        #expect(manager.workspaceGroups.isEmpty)
        for await _ in decisions.stream { break }
        window.willReturnSheet = {}
        #expect(alerts.count == 0)
        #expect(window.attachedSheet != nil)
        #expect((window.attachedSheet === earlierSheet) == windowHasASheet)
        try setMode(0o700, of: #require(folder))
        #expect(try await controller.listings().contains { $0.id == id })
    }

    // MARK: Helpers

    /// Tells when it is asked for its sheet.
    private final class SheetWindow: NSWindow {
        var willReturnSheet: () -> Void = {}

        override var attachedSheet: NSWindow? {
            willReturnSheet()
            return super.attachedSheet
        }
    }

    /// Counts alerts that block the app, and ends each one.
    @MainActor
    private final class AppModalAlerts {
        private(set) var count = 0
        private var timer: Timer?

        init() {
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard NSApp.modalWindow != nil else { return }
                    self?.count += 1
                    NSApp.abortModal()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        func stop() { timer?.invalidate() }
    }

    /// The app's own folder of saved groups, a temporary one in tests.
    private func copyFolder(of id: UUID) throws -> URL {
        let folders = try FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: nil
        )
        return try #require(folders.first {
            $0.lastPathComponent.hasPrefix("cmux-saved-workspace-groups-")
                && FileManager.default.fileExists(atPath: $0.appendingPathComponent("\(id.uuidString).json").path)
        })
    }

    private func setMode(_ mode: Int, of folder: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
    }

    /// Makes a group of two workspaces beside a loose one.
    private func makeGroup(isSaved: Bool) async throws -> UUID {
        let members = try (0..<2).map { _ in
            try #require(manager.addWorkspaceIfActive(placementOverride: .end, autoWelcomeIfNeeded: false))
        }
        try #require(manager.tabs.count == 3)
        let id = try #require(manager.createWorkspaceGroup(name: "Tribe", childWorkspaceIds: members.map(\.id)))
        if isSaved {
            _ = try await controller.save(groupId: id, in: manager)
            savedIds.append(id)
        }
        return id
    }

    private func delete(_ id: UUID, _ route: Route, _ force: String = "") async throws -> Reply {
        let target = #""group_id":"\#(id.uuidString)","window_id":"\#(windowId.uuidString)"\#(force)"#
        switch route {
        case .method:
            return try await send("{\(target),\"close_workspaces\":true}")
        case .action:
            let params = try JSONSerialization.jsonObject(with: Data("{\(target),\"action\":\"delete\"}".utf8))
            switch TerminalController.shared.v2MobileWorkspaceGroupAction(
                params: try #require(params as? [String: Any])
            ) {
            case .ok: return Reply()
            case .err(let code, let message, _): return Reply(code: code, message: message)
            }
        }
    }

    /// Sends `workspace.group.delete` through the app's socket dispatcher.
    private func send(_ params: String) async throws -> Reply {
        let line = #"{"id":"test","method":"workspace.group.delete","params":\#(params)}"#
        let response = try #require(
            await TerminalController.shared.processCommandUsingSocketExecutionPolicyAsync(line)
        )
        let decoded = try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
        let error = decoded["error"] as? [String: Any]
        let result = decoded["result"] as? [String: Any]
        return Reply(
            code: error?["code"] as? String, message: error?["message"] as? String,
            closedCount: result?["closed_workspace_count"] as? Int, operation: result?["operation"] as? String
        )
    }

    private func tearDown() {
        app.unregisterMainWindowContextForTesting(windowId: windowId)
        for id in savedIds { controller.saver.queue.delete(id, revision: nil) }
    }
}
