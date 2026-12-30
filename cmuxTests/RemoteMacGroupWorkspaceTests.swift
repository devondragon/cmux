import AppKit
import CmuxRemoteMac
import CmuxSettings
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

extension MobileHostAuthorizationTests {
    /// Fork: new workspaces in a host's group that a paired Mac asks for.
    /// Nested because the connections report to the shared host service.
    @MainActor
    @Suite(.serialized, .exclusiveAppContext, .timeLimit(.minutes(1)))
    final class RemoteMacGroupWorkspaceTests {
        private let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("remote-mac-group-\(UUID().uuidString)", isDirectory: true)
        private let previousApp = AppDelegate.shared
        private let previousManager = TerminalController.shared.activeTabManagerForCallerNotification()
        private let app: AppDelegate
        private let manager = TabManager(autoWelcomeIfNeeded: false)
        private let windowID: UUID
        private let group: UUID
        /// Where the group's header is. The other workspaces are somewhere else.
        private var groupDirectory: String { folder.appendingPathComponent("group").path }

        /// A window with "Other", which is selected, and the group "Header", "a" and "b". New
        /// workspaces go to the group's end, because the cmux.json says so for its directory.
        init() throws {
            app = previousApp ?? AppDelegate()
            AppDelegate.shared = app
            let directories = ["group", "other"].map { [folder] in folder.appendingPathComponent($0) }
            for directory in directories {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let config = folder.appendingPathComponent("cmux.json")
            try JSONSerialization.data(withJSONObject: [
                "workspaceGroups": ["byCwd": [directories[0].path: ["newWorkspacePlacement": "end"]]]
            ]).write(to: config)
            let store = CmuxConfigStore(globalConfigPath: config.path, localConfigPath: nil, startFileWatchers: false)
            store.loadAll()
            windowID = app.registerMainWindowContextForTesting(tabManager: manager, cmuxConfigStore: store)

            let other = try #require(manager.tabs.first)
            other.setCustomTitle("Other")
            other.currentDirectory = directories[1].path
            let members = try [("Header", 0), ("a", 1), ("b", 1)].map { [manager] title, directory -> UUID in
                try #require(manager.addWorkspaceIfActive(
                    title: title, workingDirectory: directories[directory].path, select: false,
                    placementOverride: .end, autoWelcomeIfNeeded: false
                )).id
            }
            group = try #require(manager.createWorkspaceGroup(
                name: "Website", childWorkspaceIds: members, selectAnchor: false
            ))
            manager.selectWorkspace(other)
            TerminalController.shared.setActiveTabManager(manager)
        }

        private func tearDown() {
            manager.tabs.forEach { $0.teardownAllPanels() }
            app.unregisterMainWindowContextForTesting(windowId: windowID)
            app.forgetRecoverableMainWindowRoute(windowId: windowID)
            TerminalController.shared.setActiveTabManager(previousManager)
            AppDelegate.shared = previousApp
            try? FileManager.default.removeItem(at: folder)
        }

        /// The titles of the group's workspaces, in order. A workspace without a name of its own is "new".
        private var members: [String] {
            manager.tabs.filter { $0.groupId == group }.map { $0.customTitle ?? "new" }
        }

        /// Sends one `workspace.create` over a connection of this kind.
        private func create(
            _ params: [String: Any], from authorization: MobileHostConnectionAuthorizationContext? = nil
        ) async throws -> PairedMacTestClient.Reply {
            let ends = MemoryByteTransport.pair()
            let authorization = authorization ?? .pairedMac(MobileHostAuthorizationTests.newMacID())
            let serving = Task {
                _ = await MobileHostService.acceptTransport(
                    ends.host, authorization: authorization, registry: MobileHostConnectionRegistry(),
                    remoteControlDisabledByPolicy: { false }, isCurrent: { true }
                )
            }
            let client = PairedMacTestClient(ends.laptop)
            let reply = try await client.request("workspace.create", params)
            await client.close()
            await serving.value
            return reply
        }

        private func created(by reply: PairedMacTestClient.Reply) throws -> Workspace {
            #expect(reply.errorCode == nil)
            let id = try #require(reply.result["created_workspace_id"] as? String)
            return try #require(manager.tabs.first { $0.id.uuidString == id })
        }

        @Test func aPairedMacsWorkspaceGoesWhereTheGroupsOwnPlusPutsIt() async throws {
            defer { tearDown() }
            let selected = manager.selectedTabId
            // A focus on this Mac isn't the laptop's to take.
            let reply = try await create(["group_id": group.uuidString, "title": " docs ", "focus": true])
            let workspace = try created(by: reply)
            #expect(members == ["Header", "a", "b", "docs"])
            #expect(workspace.currentDirectory == groupDirectory)
            #expect(manager.selectedTabId == selected)
            #expect(manager.tabs.count == 5)

            // The laptop opens it from this answer.
            let listed = try #require(reply.result["workspaces"] as? [[String: Any]])
            #expect(listed.compactMap { $0["id"] as? String } == [workspace.id.uuidString])
            #expect((listed.first?["terminals"] as? [Any])?.count == 1)

            #expect(try created(by: await create(["group_id": group.uuidString])).customTitle == nil)
            #expect(members == ["Header", "a", "b", "docs", "new"])
        }

        /// The person at the host works in another window.
        @Test func anotherWindowInFrontGetsNothing() async throws {
            defer { tearDown() }
            // The app looks for the group only in contexts that have a window.
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            defer { window.close() }
            try #require(app.mainWindowContext(for: manager)).window = window
            let other = TabManager(autoWelcomeIfNeeded: false)
            let otherID = app.registerMainWindowContextForTesting(tabManager: other)
            defer {
                other.tabs.forEach { $0.teardownAllPanels() }
                app.unregisterMainWindowContextForTesting(windowId: otherID)
                app.forgetRecoverableMainWindowRoute(windowId: otherID)
            }
            TerminalController.shared.setActiveTabManager(other)
            let before = other.tabs.map(\.id)
            _ = try created(by: await create(["group_id": group.uuidString, "title": "docs"]))
            #expect(members == ["Header", "a", "b", "docs"])
            #expect(other.tabs.map(\.id) == before)
        }

        enum BadGroup: CaseIterable, Sendable { case unknown, notAnID, number, null, list }

        @Test(arguments: BadGroup.allCases)
        func aGroupThatIsNotThereGivesNoWorkspace(_ bad: BadGroup) async throws {
            defer { tearDown() }
            let value: Any = switch bad {
            case .unknown: UUID().uuidString
            case .notAnID: "Website"
            case .number: 1
            case .null: NSNull()
            case .list: [group.uuidString]
            }
            let before = manager.tabs.map(\.id)
            let reply = try await create(["group_id": value, "title": "docs"])
            #expect(reply.errorCode == (bad == .unknown ? "not_found" : "invalid_params"))
            #expect(manager.tabs.map(\.id) == before)
        }

        /// This Mac would have to ask the next one, and its view of the group would get a workspace that isn't there.
        @Test func aGroupOfAThirdMacGivesNoWorkspace() async throws {
            defer { tearDown() }
            manager.setFollowedGroup(groupId: group, FollowedGroup(
                hostID: String(repeating: "ab", count: 32), groupID: "remote-group", name: "Website"
            ))
            let before = manager.tabs.map(\.id)
            let reply = try await create(["group_id": group.uuidString])
            #expect(reply.errorCode == "invalid_state")
            #expect(manager.tabs.map(\.id) == before)
        }

        /// It would be a local shell among the third Mac's workspaces.
        @Test func anIPhoneGetsNoWorkspaceInAGroupOfAThirdMac() async throws {
            defer { tearDown() }
            manager.setFollowedGroup(groupId: group, FollowedGroup(
                hostID: String(repeating: "ab", count: 32), groupID: "remote-group", name: "Website"
            ))
            let before = manager.tabs.map(\.id)
            let phone = try MobileHostAuthorizationTests().irohAdmissionContext()
            let reply = try await create(["group_id": group.uuidString], from: phone)
            #expect(reply.errorCode == "invalid_state")
            #expect(manager.tabs.map(\.id) == before)
        }

        @Test func withoutAGroupItIsMadeAsBefore() async throws {
            defer { tearDown() }
            let workspace = try created(by: await create(["title": "notes", "focus": false]))
            #expect(workspace.customTitle == "notes")
            #expect(workspace.groupId == nil)
            #expect(members == ["Header", "a", "b"])
        }

        @Test func anIPhonesWorkspaceStillGoesToTheTop() async throws {
            defer { tearDown() }
            let phone = try MobileHostAuthorizationTests().irohAdmissionContext()
            let workspace = try created(by: await create(["group_id": group.uuidString, "title": "phone"], from: phone))
            #expect(members == ["Header", "phone", "a", "b"])
            #expect(workspace.currentDirectory != groupDirectory)
        }
    }
}
