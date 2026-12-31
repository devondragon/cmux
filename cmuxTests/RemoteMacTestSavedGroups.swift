import AppKit
import CmuxWorkspaces
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The saved groups of a laptop, in a folder of its own. The windows are the app's real ones, but no session is
/// written and no processes are looked up.
@MainActor
final class RemoteMacTestSavedGroups: SavedWorkspaceGroupHosting {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("remote-mac-saved-groups-\(UUID().uuidString)", isDirectory: true)
    private(set) lazy var store = SavedWorkspaceGroupStore<SessionWindowSnapshot>(directory: folder)
    private(set) lazy var controller = SavedWorkspaceGroupController(store: store, host: self)
    /// Runs once, before Close and Save reads what is open.
    var whileLoadingIndexes: (() async -> Void)?
    /// Runs once, right after a group opened or closed.
    var whilePersisting: (() -> Void)?

    private var app: AppDelegate { AppDelegate.shared! }

    func copy(_ id: UUID) async throws -> SavedSidebarGroup { try await store.load(id: id) }

    func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).json") }

    func session() -> AppSessionSnapshot {
        AppSessionSnapshot(
            version: SessionSnapshotSchema.currentVersion, createdAt: Date().timeIntervalSince1970,
            windows: liveManagers().filter { $0.windowId != nil }.map(window)
        )
    }

    func window(_ manager: TabManager) -> SessionWindowSnapshot {
        var window = windowShell(for: manager, keepingFrame: false)
        window.windowId = manager.windowId
        window.tabManager = manager.sessionSnapshot(includeScrollback: false)
        return window
    }

    /// Saves the open groups that have a copy, as the app does every few seconds or when it quits.
    func save(for source: SavedWorkspaceGroupCaptureSource = .automatic) async {
        controller.saver.sessionWasCaptured(session(), source: source, hasFreshAgents: true)
        #expect(await controller.saver.queue.waitForAll(within: .seconds(30)))
    }

    func tearDown() { try? FileManager.default.removeItem(at: folder) }

    // MARK: SavedWorkspaceGroupHosting

    func loadResumeIndexes() async -> ProcessDetectedResumeIndexes {
        let action = whileLoadingIndexes
        whileLoadingIndexes = nil
        await action?()
        return .cached(restorableAgentIndex: .empty)
    }

    func persistSession(keepingScrollbackOf workspaces: [Workspace]) async {
        let action = whilePersisting
        whilePersisting = nil
        action?()
    }

    func canCloseWindow(owning manager: TabManager) -> Bool { app.canCloseWindow(owning: manager) }

    func closeWindow(owning manager: TabManager) -> Bool { app.closeWindow(owning: manager) }

    func windowShell(for manager: TabManager, keepingFrame: Bool) -> SessionWindowSnapshot {
        app.windowShell(for: manager, keepingFrame: keepingFrame)
    }

    func liveManagers() -> [TabManager] { app.liveManagers() }

    func openWindow(
        _ snapshot: SessionWindowSnapshot, activate: Bool
    ) -> (manager: TabManager, panelIdsByWorkspace: [[UUID: UUID]])? {
        app.openWindow(snapshot, activate: activate)
    }

    func activate(_ manager: TabManager) { app.activate(manager) }

    func inTurn<Value: Sendable>(
        ofHosts hostIDs: Set<String>, _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        try await app.inTurn(ofHosts: hostIDs, work)
    }
}
