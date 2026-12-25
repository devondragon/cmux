import CmuxControlSocket
import CmuxCore
import CmuxSettings
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Windows that exist only as tab managers.
@MainActor
private final class StubSavedWorkspaceGroupSocketHost: SavedWorkspaceGroupHosting {
    var managers: [TabManager] = []
    /// Runs while a close or an open waits for the session file.
    var whilePersisting: (() async -> Void)?
    /// Runs during every save of a group.
    var whileSaving: (@MainActor () -> Void)?
    var refusesWindows = false
    /// A width that is not a number cannot be encoded, so the save fails.
    var sidebarWidth = 240.0
    private(set) var openedWindowActivations: [Bool] = []
    private(set) var activated: [TabManager] = []

    func addManager() -> TabManager {
        let suiteName = "cmux.saved-group-socket-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = TabManager(
            autoWelcomeIfNeeded: false,
            settings: UserDefaultsSettingsClient(defaults: defaults),
            closeTabWarningDefaults: defaults
        )
        managers.append(manager)
        return manager
    }

    func loadResumeIndexes() async -> ProcessDetectedResumeIndexes {
        ProcessDetectedResumeIndexes.cached(restorableAgentIndex: .empty)
    }

    func canCloseWindow(owning manager: TabManager) -> Bool { managers.count > 1 }

    func closeWindow(owning manager: TabManager) -> Bool {
        manager.finalizeAllWorkspacesForWindowClose()
        managers.removeAll { $0 === manager }
        return true
    }

    func windowShell(for manager: TabManager, keepingFrame: Bool) -> SessionWindowSnapshot {
        if let whileSaving {
            // Starts once the controller suspends on the store.
            Task { whileSaving() }
        }
        return SessionWindowSnapshot(
            windowId: UUID(),
            frame: nil,
            display: nil,
            tabManager: SessionTabManagerSnapshot(selectedWorkspaceIndex: nil, workspaces: []),
            sidebar: SessionSidebarSnapshot(isVisible: true, selection: .tabs, width: sidebarWidth)
        )
    }

    func persistSession(keepingScrollbackOf workspaces: [Workspace]) async {
        await whilePersisting?()
    }

    func liveManagers() -> [TabManager] { managers }

    func openWindow(
        _ snapshot: SessionWindowSnapshot, activate: Bool
    ) -> (manager: TabManager, panelIdsByWorkspace: [[UUID: UUID]])? {
        if refusesWindows { return nil }
        openedWindowActivations.append(activate)
        let stableIdentities = managers.reduce(into: Set<UUID>()) { $0.formUnion($1.liveStableIdentitySet()) }
        let workspaceIds = managers.reduce(into: Set<UUID>()) { $0.formUnion($1.liveWorkspaceIdSet()) }
        let manager = addManager()
        let panelIds = manager.restoreSessionSnapshot(
            snapshot.tabManager,
            remapClosedPanelHistory: false,
            excludingStableIdentities: stableIdentities,
            excludingWorkspaceIds: workspaceIds,
            deferBrowserPanels: true
        )
        return (manager, panelIds)
    }

    func activate(_ manager: TabManager) { activated.append(manager) }
}

@MainActor
@Suite(.serialized)
final class SavedWorkspaceGroupSocketTests {
    private static let methods = [
        "workspace.group.save", "workspace.group.close", "workspace.group.saved",
        "workspace.group.open_saved", "workspace.group.delete_saved",
    ]

    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("cmux-saved-group-socket-\(UUID().uuidString)", isDirectory: true)
    private let host = StubSavedWorkspaceGroupSocketHost()
    private let store: SavedWorkspaceGroupStore<SessionWindowSnapshot>
    private let handler: SavedWorkspaceGroupSocketHandler

    init() {
        store = SavedWorkspaceGroupStore(directory: folder)
        handler = SavedWorkspaceGroupSocketHandler(
            controller: SavedWorkspaceGroupController(store: store, host: host)
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The user can do the same about both.
    @Test func failedReadIsReportedLikeADamagedCopy() {
        let id = UUID()
        let failed = SavedWorkspaceGroupError.storage(.readFailed(id))
        let damaged = SavedWorkspaceGroupError.storage(.unreadable(id))

        #expect(handler.saveFailure(failed) == handler.saveFailure(damaged))
        #expect(handler.closeFailure(failed) == handler.closeFailure(damaged))
        #expect(handler.openFailure(failed) == handler.openFailure(damaged))
        #expect(handler.deleteFailure(failed) == handler.deleteFailure(damaged))
        #expect(handler.listFailure(failed) == handler.listFailure(damaged))
        #expect(SavedWorkspaceGroupMessage(saveError: failed) == SavedWorkspaceGroupMessage(saveError: damaged))
        #expect(SavedWorkspaceGroupMessage(closeError: failed) == SavedWorkspaceGroupMessage(closeError: damaged))
        #expect(SavedWorkspaceGroupMessage(openError: failed) == SavedWorkspaceGroupMessage(openError: damaged))
        #expect(SavedWorkspaceGroupMessage(deleteError: failed) == SavedWorkspaceGroupMessage(deleteError: damaged))
        #expect(
            SavedWorkspaceGroupMessage(deleteGroupError: failed) == SavedWorkspaceGroupMessage(deleteGroupError: damaged)
        )
    }

    // MARK: Save

    @Test func saveKeepsTheGroupOpen() async throws {
        let manager = makeWindow(workspaces: 3)
        let groupId = try makeGroup(in: manager, Array(manager.tabs[1...2]))

        let result = try ok(await handler.run(.save(groupId: groupId, manager: manager)))

        #expect(result == [
            "group_id": .string(groupId.uuidString), "saved_workspace_count": .int(2),
            "unsaved_workspaces": .array([]),
        ])
        #expect(manager.tabs.count == 3)
        #expect(manager.workspaceGroups.map(\.id) == [groupId])
        #expect(try await store.load(id: groupId).workspaceCount == 2)
    }

    @Test func saveNamesTheWorkspacesThatCannotBeSaved() async throws {
        let manager = makeWindow(workspaces: 3)
        manager.tabs[2].setCustomTitle("Cloud box")
        manager.tabs[2].cloudVMBinding = WorkspaceCloudVMBinding(vmID: "saved-group-test", isBase: false)
        let groupId = try makeGroup(in: manager, Array(manager.tabs[1...2]))

        let result = try ok(await handler.run(.save(groupId: groupId, manager: manager)))

        #expect(result["saved_workspace_count"] == .int(1))
        #expect(result["unsaved_workspaces"] == .array([.string("Cloud box")]))
    }

    /// The group follows its copy, which keeps the last workspace.
    @Test func saveOfAnEmptyGroupReportsWhatTheCopyKeeps() async throws {
        let manager = makeWindow(workspaces: 2)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]])
        _ = try ok(await handler.run(.save(groupId: groupId, manager: manager)))
        try closeLastWorkspace(of: groupId, in: manager)

        let result = try ok(await handler.run(.save(groupId: groupId, manager: manager)))

        #expect(result["saved_workspace_count"] == .int(1))
        #expect(result["unsaved_workspaces"] == .array([]))
        #expect(try await store.load(id: groupId).workspaceCount == 1)
    }

    enum SaveObstacle: CaseIterable, Sendable {
        case unknownGroup, nothingToSave, emptyOverACopy, tooManyWorkspaces, tooManyTabs, damagedCopy, writeFails, busy

        var code: String {
            switch self {
            case .unknownGroup: "not_found"
            case .nothingToSave, .emptyOverACopy: "nothing_to_save"
            case .tooManyWorkspaces: "too_many_workspaces"
            case .tooManyTabs: "too_many_tabs"
            case .damagedCopy, .writeFails: "storage_error"
            case .busy: "in_progress"
            }
        }

        var message: String {
            switch self {
            case .unknownGroup: "No open group has that ID."
            case .nothingToSave: "None of this group's workspaces can be saved."
            case .emptyOverACopy: "This group has no open workspaces, so its earlier saved copy was kept."
            case .tooManyWorkspaces:
                "A saved group can't have more than 128 workspaces, and this one would. Move some workspaces out of the group, then try again."
            case .tooManyTabs:
                "A workspace in a saved group can't have more than 512 tabs, and one in this group does. Close some of its tabs or move them to another workspace, then try again."
            case .damagedCopy:
                "An earlier saved copy of this group can't be read. Choose File > Open Saved Workspace Group, delete the copy that can't be read, then try again."
            case .writeFails: "The group couldn't be saved. Check that your disk isn't full, then try again."
            case .busy: "The group is being saved, opened, closed or deleted right now. Try again in a moment."
            }
        }
    }

    @Test(arguments: SaveObstacle.allCases)
    func saveSaysWhyItSavedNothing(_ obstacle: SaveObstacle) async throws {
        let manager = makeWindow(workspaces: 2)
        let member = manager.tabs[1]
        let extraPanelIds = (0..<512).map { _ in UUID() }
        defer { for id in extraPanelIds { member.panels[id] = nil } }
        var groupId = try makeGroup(in: manager, [member], name: "Secret")
        switch obstacle {
        case .unknownGroup: groupId = UUID()
        case .nothingToSave:
            manager.tabs[1].cloudVMBinding = WorkspaceCloudVMBinding(vmID: "saved-group-test", isBase: false)
        case .emptyOverACopy:
            _ = try ok(await handler.run(.save(groupId: groupId, manager: manager)))
            try closeLastWorkspace(of: groupId, in: manager)
            manager.workspaceGroups[0].ignoresSavedCopy = true
        case .tooManyWorkspaces: try await writeLargeCopy(of: groupId, in: manager)
        case .tooManyTabs:
            let panel = try #require(member.panels.values.first)
            for id in extraPanelIds { member.panels[id] = panel }
        case .damagedCopy: try damagedFile(groupId)
        case .writeFails: host.sidebarWidth = .nan
        case .busy: handler.controller.saver.groupsInProgress = [groupId]
        }
        let (tabs, before) = (manager.tabs.map(\.id), try? Data(contentsOf: fileURL(groupId)))

        let failure = try failure(await handler.run(.save(groupId: groupId, manager: manager)))

        #expect(failure.code == obstacle.code)
        #expect(failure.message == obstacle.message)
        if obstacle == .writeFails { try expectReason(failure) } else { #expect(failure.data.isEmpty) }
        #expect(manager.tabs.map(\.id) == tabs)
        #expect((try? Data(contentsOf: fileURL(groupId))) == before)
    }

    // MARK: Close

    @Test func closeSavesAndClosesTheGroup() async throws {
        let manager = makeWindow(workspaces: 3)
        let groupId = try makeGroup(in: manager, Array(manager.tabs[1...2]))

        let result = try ok(await handler.run(.close(groupId: groupId, manager: manager, force: false, callerPanelId: nil)))

        #expect(result["group_id"] == .string(groupId.uuidString))
        #expect(result["closed_workspace_count"] == .int(2))
        #expect(result["closed_window"] == .bool(false))
        #expect(manager.tabs.count == 1)
        #expect(try await store.load(id: groupId).workspaceCount == 2)
    }

    @Test func closeWithoutForceNamesWorkInProgressAndClosesNothing() async throws {
        let manager = makeWindow(workspaces: 3)
        let busy = manager.tabs[1]
        busy.setCustomTitle("Server")
        let panelId = try #require(busy.focusedPanelId)
        busy.updatePanelShellActivityState(panelId: panelId, state: .commandRunning)
        let groupId = try makeGroup(in: manager, Array(manager.tabs[1...2]))

        let failure = try failure(await handler.run(.close(groupId: groupId, manager: manager, force: false, callerPanelId: nil)))

        #expect(failure.code == "needs_confirmation")
        #expect(!failure.message.contains("Server"))
        let item = try object(try array(failure.data["busy"]).first)
        #expect(item["workspace_id"] == .string(busy.id.uuidString))
        #expect(item["surface_id"] == .string(panelId.uuidString))
        #expect(item["workspace_title"] == .string("Server"))
        #expect(item["tab_title"] != nil)
        #expect(try array(failure.data["unsavable"]).isEmpty)
        #expect(manager.tabs.count == 3)
        #expect(try await store.list().isEmpty)

        _ = try ok(await handler.run(.close(groupId: groupId, manager: manager, force: true, callerPanelId: nil)))
        #expect(manager.tabs.count == 1)
    }

    /// The command that asks for the close is itself a running command in its tab.
    @Test func theCallersOwnCommandDoesNotBlockTheClose() async throws {
        let manager = makeWindow(workspaces: 3)
        let caller = manager.tabs[1]
        let panelId = try startCommand(in: caller)
        let groupId = try makeGroup(in: manager, Array(manager.tabs[1...2]))

        for other in [nil, UUID()] {
            let failure = try failure(await handler.run(
                .close(groupId: groupId, manager: manager, force: false, callerPanelId: other)
            ))
            #expect(failure.code == "needs_confirmation")
        }
        _ = try ok(await handler.run(
            .close(groupId: groupId, manager: manager, force: false, callerPanelId: panelId)
        ))
        #expect(manager.tabs.count == 1)
        #expect(try await store.load(id: groupId).workspaceCount == 2)
    }

    @Test func workBesideTheCallerIsStillNamed() async throws {
        let manager = makeWindow(workspaces: 3)
        let callerPanelId = try startCommand(in: manager.tabs[1])
        let busyPanelId = try startCommand(in: manager.tabs[2])
        let groupId = try makeGroup(in: manager, Array(manager.tabs[1...2]))

        let failure = try failure(await handler.run(
            .close(groupId: groupId, manager: manager, force: false, callerPanelId: callerPanelId)
        ))

        #expect(failure.code == "needs_confirmation")
        let busy = try array(failure.data["busy"]).map { try object($0)["surface_id"] }
        #expect(busy == [.string(busyPanelId.uuidString)])
        #expect(manager.tabs.count == 3)
    }

    @Test func aTrackedAgentThatClosesItsOwnGroupIsStillNamed() async throws {
        let manager = makeWindow(workspaces: 2)
        let panelId = try startCommand(in: manager.tabs[1])
        manager.tabs[1].setAgentLifecycle(key: "codex", panelId: panelId, lifecycle: .running)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]])

        let failure = try failure(await handler.run(
            .close(groupId: groupId, manager: manager, force: false, callerPanelId: panelId)
        ))

        #expect(failure.code == "needs_confirmation")
        #expect(try object(try array(failure.data["busy"]).first)["surface_id"] == .string(panelId.uuidString))
        #expect(manager.tabs.count == 2)
    }

    @Test func aGroupWithNothingToSaveStaysOpen() async throws {
        let manager = makeWindow(workspaces: 2)
        manager.tabs[1].cloudVMBinding = WorkspaceCloudVMBinding(vmID: "saved-group-test", isBase: false)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]])

        let failure = try failure(await handler.run(
            .close(groupId: groupId, manager: manager, force: true, callerPanelId: nil)
        ))

        #expect(failure.code == "nothing_to_save")
        #expect(manager.tabs.count == 2)
        #expect(try await store.list().isEmpty)
    }

    @Test func aCopyThatWouldBeTooLargeIsRefused() async throws {
        let manager = makeWindow(workspaces: 2)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]])
        try await writeLargeCopy(of: groupId, in: manager)

        let failure = try failure(await handler.run(
            .close(groupId: groupId, manager: manager, force: true, callerPanelId: nil)
        ))

        #expect(failure.code == "too_many_workspaces")
        #expect(failure.message.contains("128"))
        #expect(manager.tabs.count == 2)
        #expect(try await store.load(id: groupId).name == "Earlier")
    }

    @Test func aGroupThatKeepsChangingStaysOpen() async throws {
        let manager = makeWindow(workspaces: 2)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]])
        var round = 0
        host.whileSaving = {
            round += 1
            manager.renameWorkspaceGroup(groupId: groupId, name: "Round \(round)")
        }

        let failure = try failure(await handler.run(
            .close(groupId: groupId, manager: manager, force: true, callerPanelId: nil)
        ))

        #expect(failure.code == "changed_while_saving")
        #expect(round == 3)
        #expect(!failure.message.contains("Round"))
        #expect(manager.tabs.count == 2)
        #expect(try await store.list().isEmpty)
    }

    @Test func anUnreadableEarlierCopyIsNotOverwritten() async throws {
        let manager = makeWindow(workspaces: 2)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]])
        try damagedFile(groupId)

        let failure = try failure(await handler.run(
            .close(groupId: groupId, manager: manager, force: true, callerPanelId: nil)
        ))

        #expect(failure.code == "storage_error")
        #expect(manager.tabs.count == 2)
        #expect(try Data(contentsOf: fileURL(groupId)) == Data("not json".utf8))
    }

    @Test func aFailedSaveGivesItsReasonApartFromTheMessage() async throws {
        let manager = makeWindow(workspaces: 2)
        let groupId = try makeGroup(in: manager, [manager.tabs[1]])
        host.sidebarWidth = .nan

        let failure = try failure(await handler.run(
            .close(groupId: groupId, manager: manager, force: true, callerPanelId: nil)
        ))

        #expect(failure.code == "storage_error")
        try expectReason(failure)
        #expect(manager.tabs.count == 2)
    }

    @Test func closeOfAnUnknownGroupIsNotFound() async throws {
        let manager = makeWindow(workspaces: 1)
        let failure = try failure(await handler.run(.close(groupId: UUID(), manager: manager, force: true, callerPanelId: nil)))
        #expect(failure.code == "not_found")
        #expect(manager.tabs.count == 1)
    }

    @Test func aSecondRequestForTheSameGroupIsInProgress() async throws {
        let manager = makeWindow(workspaces: 3)
        let groupId = try makeGroup(in: manager, Array(manager.tabs[1...2]), name: "Tribe")
        var codes: [String?] = []
        host.whilePersisting = { [handler] in
            for command in [
                SavedWorkspaceGroupSocketCommand.close(groupId: groupId, manager: manager, force: true, callerPanelId: nil),
                .open(savedGroup: "Tribe", destination: .newWindow, activate: false),
                .delete(savedGroup: "Tribe"),
                .save(groupId: groupId, manager: manager),
            ] {
                guard case .err(let code, _, _) = await handler.run(command) else { codes.append(nil); continue }
                codes.append(code)
            }
        }

        _ = try ok(await handler.run(.close(groupId: groupId, manager: manager, force: false, callerPanelId: nil)))

        #expect(codes == Array(repeating: "in_progress", count: 4))
        #expect(try await store.load(id: groupId).workspaceCount == 2)
    }

    // MARK: List

    @Test func listDescribesReadableAndUnreadableGroups() async throws {
        #expect(try ok(await handler.run(.list)) == ["groups": .array([])])
        let saved = try await save("Tribe", workspaces: 2, savedAt: Date(timeIntervalSince1970: 1_797_872_400))
        let damaged = try damagedFile()

        let groups = try array(try ok(await handler.run(.list))["groups"]).map { try object($0) }

        #expect(groups.count == 2)
        #expect(groups.first { $0["id"] == .string(saved.uuidString) } == [
            "id": .string(saved.uuidString), "name": .string("Tribe"), "workspace_count": .int(2),
            "saved_at": .string("2026-12-21T17:00:00Z"), "readable": .bool(true), "open": .bool(false),
        ])
        let unreadable = try #require(groups.first { $0["id"] == .string(damaged.uuidString) })
        #expect(unreadable["readable"] == .bool(false))
        #expect(unreadable["name"] == .null)
        #expect(unreadable["workspace_count"] == .null)
        #expect(unreadable["open"] == .bool(false))
    }

    /// Also a group that does not follow its copy.
    @Test func listMarksOpenGroups() async throws {
        let closed = try await save("Closed", workspaces: 1)
        let manager = makeWindow(workspaces: 3)
        let following = try makeGroup(in: manager, [manager.tabs[1]])
        let ignoring = try makeGroup(in: manager, [manager.tabs[2]])
        for id in [following, ignoring] { _ = try ok(await handler.run(.save(groupId: id, manager: manager))) }
        let index = try #require(manager.workspaceGroups.firstIndex { $0.id == ignoring })
        manager.workspaceGroups[index].ignoresSavedCopy = true

        let groups = try array(try ok(await handler.run(.list))["groups"]).map { try object($0) }

        #expect(groups.count == 3)
        for group in groups {
            #expect(group["open"] == .bool(group["id"] != .string(closed.uuidString)))
        }
    }

    @Test func aFolderThatCannotBeReadIsAStorageError() async throws {
        // A file where the folder belongs.
        try Data("x".utf8).write(to: folder)
        for command in [
            SavedWorkspaceGroupSocketCommand.list,
            .open(savedGroup: "Tribe", destination: .newWindow, activate: false),
            .delete(savedGroup: "Tribe"),
        ] {
            let failure = try failure(await handler.run(command))
            #expect(failure.code == "storage_error")
            try expectReason(failure)
            #expect(!failure.message.contains(folder.lastPathComponent))
        }
    }

    // MARK: Open

    @Test(arguments: [true, false])
    func openMatchesWholeNamesInAnyCaseAndPassesFocusOn(activate: Bool) async throws {
        let manager = makeWindow(workspaces: 1)
        let groupId = try await save("Side Projects", workspaces: 2)

        let partial = try failure(await handler.run(
            .open(savedGroup: "Side", destination: .newWindow, activate: activate)
        ))
        #expect(partial.code == "not_found")

        let result = try ok(await handler.run(
            .open(savedGroup: "side projects", destination: .newWindow, activate: activate)
        ))

        #expect(result == [
            "group_id": .string(groupId.uuidString), "opened": .bool(true),
            "still_saved": .bool(true), "open_outside_group": .bool(false), "missing_workspaces": .array([]),
        ])
        #expect(host.openedWindowActivations == [activate])
        #expect(manager.tabs.count == 1)
        #expect(try await store.list().map(\.id) == [groupId])
    }

    @Test func openInAWindowWithoutFocusKeepsItsSelection() async throws {
        let manager = makeWindow(workspaces: 1)
        let selected = manager.selectedTabId
        let groupId = try await save("Tribe", workspaces: 2)

        _ = try ok(await handler.run(
            .open(savedGroup: groupId.uuidString, destination: .window(manager), activate: false)
        ))

        #expect(manager.tabs.count == 3)
        #expect(manager.selectedTabId == selected)
        #expect(host.activated.isEmpty)
        #expect(host.openedWindowActivations.isEmpty)
    }

    @Test func aGroupNamedLikeAnotherGroupsIdIsNotMistakenForIt() async throws {
        let first = try await save("Tribe", workspaces: 1)
        let second = try await save(first.uuidString, workspaces: 1)

        #expect(try ok(await handler.run(.delete(savedGroup: first.uuidString)))["group_id"] == .string(first.uuidString))
        #expect(try ok(await handler.run(.delete(savedGroup: first.uuidString)))["group_id"] == .string(second.uuidString))
    }

    /// An ID names its file, so the other saved groups are not read. A folder
    /// that can't be listed shows that nothing looks for them.
    @Test func anIdIsFoundWithoutListingEveryGroup() async throws {
        let first = try await save("Tribe", workspaces: 1)
        let second = try await save("Side projects", workspaces: 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        #expect(try failure(await handler.run(.list)).code == "storage_error")

        #expect(try ok(await handler.run(.delete(savedGroup: first.uuidString)))["group_id"] == .string(first.uuidString))
        let opened = try ok(await handler.run(
            .open(savedGroup: second.uuidString.lowercased(), destination: .newWindow, activate: false)
        ))
        #expect(opened["opened"] == .bool(true))
    }

    @Test func aSharedNameListsTheIdsAndChangesNothing() async throws {
        let first = try await save("Tribe", workspaces: 1)
        let second = try await save("TRIBE", workspaces: 1)

        for command in [
            SavedWorkspaceGroupSocketCommand.open(savedGroup: "tribe", destination: .newWindow, activate: false),
            .delete(savedGroup: "tribe"),
        ] {
            let failure = try failure(await handler.run(command))
            #expect(failure.code == "ambiguous_name")
            let ids = try array(failure.data["ids"])
            #expect(ids.count == 2)
            #expect(ids.contains(.string(first.uuidString)))
            #expect(ids.contains(.string(second.uuidString)))
        }
        #expect(try await store.list().count == 2)
    }

    @Test func anUngroupedGroupDoesNotOpenAndStaysSaved() async throws {
        let manager = makeWindow(workspaces: 1)
        let groupId = try await save("Tribe", workspaces: 2)
        _ = try ok(await handler.run(.open(savedGroup: "Tribe", destination: .window(manager), activate: false)))
        manager.ungroupWorkspaceGroup(groupId: groupId)

        let result = try ok(await handler.run(
            .open(savedGroup: "Tribe", destination: .window(manager), activate: false)
        ))

        #expect(result["opened"] == .bool(false))
        #expect(result["still_saved"] == .bool(true))
        #expect(result["open_outside_group"] == .bool(true))
        #expect(manager.tabs.count == 3)
    }

    @Test func anEmptyGroupThatDoesNotOpenIsNotOpenSomewhereElse() async throws {
        let groupId = try await save("Tribe", workspaces: 1)
        var copy = try await store.load(id: groupId)
        copy.snapshot.tabManager.workspaces = []
        copy.workspaceCount = 0
        try await store.save(copy)
        host.refusesWindows = true

        let result = try ok(await handler.run(.open(savedGroup: "Tribe", destination: .newWindow, activate: false)))

        #expect(result == [
            "group_id": .string(groupId.uuidString), "opened": .bool(false),
            "still_saved": .bool(true), "open_outside_group": .bool(false), "missing_workspaces": .array([]),
        ])
    }

    @Test func workspacesThatDoNotOpenAreNamedAndStaySaved() async throws {
        let manager = makeWindow(workspaces: 1)
        let groupId = try await save("Tribe", workspaces: 2)
        var copy = try await store.load(id: groupId)
        copy.snapshot.tabManager.workspaces[1].customTitle = "Broken"
        copy.snapshot.tabManager.workspaces[1].layout = .pane(
            SessionPaneLayoutSnapshot(panelIds: [], selectedPanelId: nil)
        )
        try await store.save(copy)

        let result = try ok(await handler.run(
            .open(savedGroup: "Tribe", destination: .window(manager), activate: false)
        ))

        #expect(result["opened"] == .bool(true))
        #expect(result["still_saved"] == .bool(true))
        #expect(result["open_outside_group"] == .bool(false))
        #expect(result["missing_workspaces"] == .array([.string("Broken")]))
        #expect(manager.tabs.count == 2)
        let saved = try await store.load(id: groupId).snapshot.tabManager.workspaces
        #expect(saved.map(\.stableId) == copy.snapshot.tabManager.workspaces.map(\.stableId))
        #expect(saved.last?.customTitle == "Broken")
    }

    @Test func anUnreadableGroupCannotOpenButCanBeDeleted() async throws {
        let id = try damagedFile()

        let failure = try failure(await handler.run(
            .open(savedGroup: id.uuidString, destination: .newWindow, activate: false)
        ))
        #expect(failure.code == "storage_error")
        #expect(try await store.list().count == 1)

        _ = try ok(await handler.run(.delete(savedGroup: id.uuidString)))
        #expect(try await store.list().isEmpty)
    }

    // MARK: Requests

    @Test func theMethodsAreAdvertisedAndOnlyFocusWhenAsked() {
        let advertised = TerminalController.shared.v2CapabilitiesWithBrowserDesignMode(params: [:])["methods"] as? [String] ?? []
        for method in Self.methods { #expect(advertised.contains(method)) }
        func allowsFocus(_ focus: Bool) -> Bool {
            TerminalController.socketCommandAllowsInAppFocusMutations(
                commandKey: "workspace.group.open_saved", isV2: true, params: ["focus": focus]
            )
        }
        #expect(allowsFocus(true))
        #expect(!allowsFocus(false))
    }

    /// The iPhone app never learns of these methods.
    @Test func mobileCapabilitiesDoNotListIt() {
        for method in Self.methods {
            #expect(!MobileHostService.mobileHostCapabilities.contains { $0.hasPrefix(method) })
            #if DEBUG
            #expect(!MobileHostService.irohReleaseGateRPCMethods.contains(method))
            #endif
        }
    }

    @Test(arguments: [
        ("workspace.group.save", #"{}"#),
        ("workspace.group.save", #"{"group_id":"nope"}"#),
        ("workspace.group.close", #"{}"#),
        ("workspace.group.close", #"{"group_id":"nope"}"#),
        ("workspace.group.close", #"{"group_id":"1EA7D9C4-0000-4000-8000-00000000A001","force":"yes"}"#),
        (
            "workspace.group.close",
            #"{"group_id":"1EA7D9C4-0000-4000-8000-00000000A001","caller_surface_id":7}"#
        ),
        ("workspace.group.open_saved", #"{}"#),
        ("workspace.group.open_saved", #"{"saved_group":" "}"#),
        ("workspace.group.open_saved", #"{"saved_group":"Tribe","current_window":1}"#),
        ("workspace.group.open_saved", #"{"saved_group":"Tribe","focus":"true"}"#),
        ("workspace.group.delete_saved", #"{"saved_group":7}"#),
    ])
    func malformedRequestsAreInvalid(method: String, params: String) async throws {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        let response = try await fixture.send(method: method, params: params)
        #expect(response["ok"] as? Bool == false)
        #expect((response["error"] as? [String: Any])?["code"] as? String == "invalid_params")
    }

    @Test func closeTakesTheCallerFromItsOwnParameter() throws {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        let workspace = try #require(fixture.manager.tabs.first)
        let panelId = try #require(workspace.focusedPanelId)
        let groupId = try #require(
            fixture.manager.createWorkspaceGroup(name: "Tribe", childWorkspaceIds: [workspace.id])
        )
        func caller(_ params: [String: JSONValue]) throws -> UUID? {
            let command = try fixture.command(
                "workspace.group.close",
                params.merging(["group_id": .string(groupId.uuidString)]) { current, _ in current }
            )
            guard case .close(_, _, _, let callerPanelId) = command else {
                Issue.record("expected a close")
                return nil
            }
            return callerPanelId
        }

        #expect(try caller(["caller_surface_id": .string(panelId.uuidString)]) == panelId)
        #expect(try caller([
            "caller_surface_id": .string(panelId.uuidString), "window_id": .string(fixture.windowId.uuidString),
        ]) == panelId)
        #expect(try caller(["caller_surface_id": .string("nope")]) == nil)
        #expect(try caller(["caller_surface_id": .null]) == nil)
        #expect(try caller(["surface_id": .string(panelId.uuidString)]) == nil)
    }

    /// The CLI sends the terminal it runs in, because the surface ID it has is inherited.
    /// `/dev/null` and `/dev/zero` stand in for terminals.
    @Test(arguments: [false, true])
    func theCallersTTYMustBelongToItsTab(inDock: Bool) throws {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        // The fixture's window has no NSWindow, so TTY lookups find its tabs only this way.
        let appDelegate = try #require(AppDelegate.shared)
        let previousManager = appDelegate.tabManager
        appDelegate.tabManager = fixture.manager
        defer { appDelegate.tabManager = previousManager }
        let workspace = try #require(fixture.manager.tabs.first)
        let panelId = try #require(workspace.focusedPanelId)
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        let other = try #require(workspace.newTerminalSurface(inPane: pane, focus: false))
        let groupId = try #require(
            fixture.manager.createWorkspaceGroup(name: "Tribe", childWorkspaceIds: [workspace.id])
        )
        workspace.registerReportedSurfaceTTYName("/dev/null", panelId: panelId)
        if inDock {
            let dock = workspace.requiredDockSplitForTesting
            let transfer = try #require(workspace.detachSurface(panelId: panelId))
            let dockPane = try #require(dock.bonsplitController.allPaneIds.first)
            #expect(dock.attachDetachedSurface(transfer, inPane: dockPane, focus: false) == panelId)
        }
        func caller(_ surfaceId: UUID, _ tty: JSONValue) throws -> UUID? {
            let command = try fixture.command("workspace.group.close", [
                "group_id": .string(groupId.uuidString),
                "caller_surface_id": .string(surfaceId.uuidString), "caller_tty": tty,
            ])
            guard case .close(_, _, _, let callerPanelId) = command else { return nil }
            return callerPanelId
        }

        #expect(try caller(panelId, .string("null")) == panelId)
        #expect(try caller(panelId, .string("/dev/null")) == panelId)
        #expect(try caller(panelId, .string("zero")) == nil)
        #expect(try caller(panelId, .string("ttys-none")) == nil)
        #expect(try caller(panelId, .int(3)) == nil)
        #expect(try caller(other.id, .string("null")) == nil)
        // Two tabs claim the TTY, so it says nothing.
        workspace.registerReportedSurfaceTTYName("/dev/null", panelId: other.id)
        #expect(try caller(panelId, .string("null")) == nil)
    }

    @Test func aNamedWindowIsTheOnlyOneUsed() async throws {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        let other = fixture.addWindow()
        let workspace = try #require(fixture.manager.tabs.first)
        let groupId = try #require(
            fixture.manager.createWorkspaceGroup(name: "Tribe", childWorkspaceIds: [workspace.id])
        )

        let close = try await fixture.send(
            method: "workspace.group.close",
            params: #"{"group_id":"\#(groupId.uuidString)","window_id":"\#(other.windowId.uuidString)","force":true}"#
        )
        let error = try #require(close["error"] as? [String: Any])
        #expect(error["code"] as? String == "not_found")
        #expect(error["message"] as? String == String(
            localized: "socket.savedWorkspaceGroups.groupNotInWindow",
            defaultValue: "The group isn't in that window. Nothing was closed."
        ))
        #expect(fixture.manager.workspaceGroups.contains { $0.id == groupId })

        let save = try await fixture.send(
            method: "workspace.group.save",
            params: #"{"group_id":"\#(groupId.uuidString)","window_id":"\#(other.windowId.uuidString)"}"#
        )
        let saveError = try #require(save["error"] as? [String: Any])
        #expect(saveError["code"] as? String == "not_found")
        #expect(saveError["message"] as? String == "The group isn't in that window.")
        guard case .save(groupId, let owner) = try fixture.command("workspace.group.save", [
            "group_id": .string(groupId.uuidString), "window_id": .string(fixture.windowId.uuidString),
        ]) else {
            Issue.record("expected a save")
            return
        }
        #expect(owner === fixture.manager)

        func destination(_ params: [String: JSONValue]) throws -> TabManager? {
            let command = try fixture.command(
                "workspace.group.open_saved", params.merging(["saved_group": .string("Tribe")]) { current, _ in current }
            )
            guard case .open(_, .window(let manager), _) = command else { return nil }
            return manager
        }
        #expect(try destination(["window_id": .string(other.windowId.uuidString)]) === other.manager)
        #expect(try destination([
            "window_id": .string(other.windowId.uuidString), "workspace_id": .string(workspace.id.uuidString),
        ]) === other.manager)
        #expect(try destination([
            "current_window": .bool(true), "workspace_id": .string(workspace.id.uuidString),
        ]) === fixture.manager)
        #expect(try destination(["workspace_id": .string(workspace.id.uuidString)]) == nil)

        let unknown = try await fixture.send(
            method: "workspace.group.open_saved",
            params: #"{"saved_group":"Tribe","window_id":"\#(UUID().uuidString)"}"#
        )
        #expect((unknown["error"] as? [String: Any])?["code"] as? String == "not_found")
        #expect((unknown["error"] as? [String: Any])?["message"] as? String == String(
            localized: "socket.savedWorkspaceGroups.windowNotFound", defaultValue: "That window isn't open."
        ))
    }

    @Test func requestsReachTheHandlerThroughTheSocketDispatcher() async throws {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        let workspace = try #require(fixture.manager.tabs.first)
        let panelId = try #require(workspace.focusedPanelId)
        workspace.updatePanelShellActivityState(panelId: panelId, state: .commandRunning)
        let groupId = try #require(
            fixture.manager.createWorkspaceGroup(name: "Tribe", childWorkspaceIds: [workspace.id])
        )
        let count = fixture.manager.tabs.count

        let close = try await fixture.send(
            method: "workspace.group.close",
            params: #"{"group_id":"\#(groupId.uuidString)","window_id":"\#(fixture.windowId.uuidString)"}"#
        )
        #expect((close["error"] as? [String: Any])?["code"] as? String == "needs_confirmation")
        #expect(fixture.manager.tabs.count == count)

        let save = try await fixture.send(
            method: "workspace.group.save",
            params: #"{"group_id":"\#(UUID().uuidString)","window_id":"\#(fixture.windowId.uuidString)"}"#
        )
        #expect((save["error"] as? [String: Any])?["code"] as? String == "not_found")

        let saved = try await fixture.send(method: "workspace.group.saved", params: "{}")
        #expect(saved["ok"] as? Bool == true)
        #expect((saved["result"] as? [String: Any])?["groups"] is [Any])

        let missing = try await fixture.send(
            method: "workspace.group.open_saved", params: #"{"saved_group":"\#(UUID().uuidString)"}"#
        )
        #expect((missing["error"] as? [String: Any])?["code"] as? String == "not_found")

        let window = try await fixture.send(
            method: "workspace.group.open_saved",
            params: #"{"saved_group":"Tribe","current_window":true,"window_id":"\#(UUID().uuidString)"}"#
        )
        #expect((window["error"] as? [String: Any])?["code"] as? String == "not_found")
    }

    /// Calls the handler past the relay's own allowlist, as if that check had been missed.
    @Test(arguments: methods)
    func requestsFromARemoteHostAreRefused(method: String) async throws {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        let workspace = try #require(fixture.manager.tabs.first)
        let connectionId = try fixture.connectRemote(workspace)
        let groupId = try #require(
            fixture.manager.createWorkspaceGroup(name: "Tribe", childWorkspaceIds: [workspace.id])
        )
        let count = fixture.manager.tabs.count

        let response = try await TerminalController.shared.savedWorkspaceGroupResponse(ControlRequest(
            id: .string("relayed"),
            method: method,
            params: [
                "group_id": .string(groupId.uuidString),
                "saved_group": .string("Tribe"),
                "force": .bool(true),
                WorkspaceRemoteRelayCommandRewriter.remoteWorkspaceIDKey: .string(workspace.id.uuidString),
                WorkspaceRemoteRelayCommandRewriter.connectionIDKey: .string(connectionId.uuidString),
            ]
        ))

        let decoded = try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
        #expect((decoded["error"] as? [String: Any])?["code"] as? String == "remote_relay_method_denied")
        #expect(fixture.manager.tabs.count == count)
        #expect(fixture.manager.workspaceGroups.contains { $0.id == groupId })
    }

    // MARK: Helpers

    @MainActor
    private final class AddedWindows {
        var ids: [UUID] = []
    }

    /// A window the app's own socket dispatcher can find. Nothing here closes or opens anything.
    @MainActor
    private struct Fixture {
        let manager = TabManager(autoWelcomeIfNeeded: false)
        let windowId: UUID
        private let addedWindows = AddedWindows()
        private let appDelegate: AppDelegate
        private let previousAppDelegate: AppDelegate?

        init() {
            previousAppDelegate = AppDelegate.shared
            appDelegate = previousAppDelegate ?? AppDelegate()
            windowId = appDelegate.registerMainWindowContextForTesting(tabManager: manager)
            AppDelegate.shared = appDelegate
        }

        func tearDown() {
            for workspace in manager.tabs where workspace.isRemoteWorkspace {
                workspace.disconnectRemoteConnection(clearConfiguration: true)
            }
            for id in addedWindows.ids + [windowId] {
                appDelegate.unregisterMainWindowContextForTesting(windowId: id)
            }
            AppDelegate.shared = previousAppDelegate
        }

        func addWindow() -> (manager: TabManager, windowId: UUID) {
            let manager = TabManager(autoWelcomeIfNeeded: false)
            let windowId = appDelegate.registerMainWindowContextForTesting(tabManager: manager)
            addedWindows.ids.append(windowId)
            return (manager, windowId)
        }

        func command(_ method: String, _ params: [String: JSONValue]) throws -> SavedWorkspaceGroupSocketCommand {
            try TerminalController.shared.savedWorkspaceGroupCommand(
                ControlRequest(id: .string("test"), method: method, params: params)
            ).get()
        }

        func send(method: String, params: String) async throws -> [String: Any] {
            let line = #"{"id":"test","method":"\#(method)","params":\#(params)}"#
            let response = try #require(
                await TerminalController.shared.processCommandUsingSocketExecutionPolicyAsync(line)
            )
            return try #require(JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
        }

        func connectRemote(_ workspace: Workspace) throws -> UUID {
            let panelId = try #require(workspace.focusedPanelId)
            try #require(workspace.configureRemoteConnection(WorkspaceRemoteConfiguration(
                transport: .ssh,
                terminalTransport: .ssh,
                destination: "tiny@remote-only",
                port: 22,
                identityFile: nil,
                sshOptions: [],
                localProxyPort: nil,
                relayPort: 22050,
                relayID: "cmux-saved-group-relay",
                relayToken: String(repeating: "b", count: 64),
                localSocketPath: nil,
                terminalStartupCommand: "cmux remote-shell",
                preserveAfterTerminalExit: true,
                persistentDaemonSlot: "cmux-saved-group-relay",
                skipDaemonBootstrap: false
            ), autoConnect: false))
            workspace.trackRemoteTerminalSurface(panelId)
            let connectionId = UUID()
            workspace.activeRemoteSessionControllerID = connectionId
            return connectionId
        }
    }

    private func makeWindow(workspaces count: Int) -> TabManager {
        let manager = host.addManager()
        while manager.tabs.count < count {
            manager.addWorkspaceIfActive(placementOverride: .end, autoWelcomeIfNeeded: false)
        }
        for workspace in manager.tabs {
            for panelId in workspace.panels.keys {
                workspace.updatePanelShellActivityState(panelId: panelId, state: .promptIdle)
            }
        }
        return manager
    }

    private func makeGroup(in manager: TabManager, _ members: [Workspace], name: String = "Group") throws -> UUID {
        try #require(manager.createWorkspaceGroup(name: name, childWorkspaceIds: members.map(\.id)))
    }

    /// Closes a new group into a saved copy and returns its id.
    private func save(
        _ name: String, workspaces: Int, savedAt: Date = Date(timeIntervalSince1970: 0)
    ) async throws -> UUID {
        let manager = makeWindow(workspaces: workspaces + 1)
        let groupId = try makeGroup(in: manager, Array(manager.tabs.dropFirst()), name: name)
        _ = try ok(await handler.run(.close(groupId: groupId, manager: manager, force: true, callerPanelId: nil)))
        host.managers.removeAll { $0 === manager }
        var copy = try await store.load(id: groupId)
        copy.savedAt = savedAt
        try await store.save(copy)
        return groupId
    }

    /// Leaves the group open, empty and pinned.
    private func closeLastWorkspace(of groupId: UUID, in manager: TabManager) throws {
        manager.setWorkspaceGroupPinned(groupId: groupId, isPinned: true)
        manager.closeWorkspace(try #require(manager.tabs.first { $0.groupId == groupId }), recordHistory: false)
        try #require(manager.workspaceGroups.first { $0.id == groupId }?.isEmpty == true)
    }

    /// Writes a copy that is as large as a copy can be.
    private func writeLargeCopy(of groupId: UUID, in manager: TabManager) async throws {
        let waiting = (0..<128).map { _ in
            var workspace = manager.tabs[1].sessionSnapshot(includeScrollback: false)
            workspace.stableId = UUID()
            return workspace
        }
        var shell = host.windowShell(for: manager, keepingFrame: false)
        shell.tabManager.workspaces = waiting
        shell.tabManager.workspaceGroups = [
            SessionWorkspaceGroupSnapshot(id: groupId, name: "Earlier", isCollapsed: false),
        ]
        try await store.save(SavedSidebarGroup(
            id: groupId, name: "Earlier", workspaceCount: waiting.count,
            savedAt: Date(timeIntervalSince1970: 0), closedItsWindow: false, snapshot: shell
        ))
    }

    private func startCommand(in workspace: Workspace) throws -> UUID {
        let panelId = try #require(workspace.focusedPanelId)
        workspace.updatePanelShellActivityState(panelId: panelId, state: .commandRunning)
        return panelId
    }

    private func fileURL(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    @discardableResult
    private func damagedFile(_ id: UUID = UUID()) throws -> UUID {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: fileURL(id))
        return id
    }

    /// The system's reason can name a file, so it is in the data and not in the message.
    private func expectReason(_ failure: Failure) throws {
        guard case .string(let reason)? = failure.data["reason"] else {
            Issue.record("expected a reason")
            return
        }
        #expect(!reason.isEmpty)
        #expect(!failure.message.contains(reason))
    }

    private func ok(_ result: ControlCallResult) throws -> [String: JSONValue] {
        guard case .ok(let value) = result else {
            Issue.record("expected a result, got \(result)")
            return [:]
        }
        return try object(value)
    }

    private typealias Failure = (code: String, message: String, data: [String: JSONValue])

    private func failure(_ result: ControlCallResult) throws -> Failure {
        guard case .err(let code, let message, let data) = result else {
            Issue.record("expected an error, got \(result)")
            return ("", "", [:])
        }
        #expect(!message.isEmpty)
        return (code, message, try data.map(object) ?? [:])
    }

    private func object(_ value: JSONValue?) throws -> [String: JSONValue] {
        guard case .object(let object)? = value else { throw CocoaError(.coderInvalidValue) }
        return object
    }

    private func array(_ value: JSONValue?) throws -> [JSONValue] {
        guard case .array(let array)? = value else { throw CocoaError(.coderInvalidValue) }
        return array
    }
}
