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

    // MARK: Helpers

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
