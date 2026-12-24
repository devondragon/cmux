import AppKit
import Foundation

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Stands in for the app delegate, so no window closes and no session file is written.
@MainActor
final class StubSavedWorkspaceGroupHost: SavedWorkspaceGroupHosting {
    static let frame = SessionRectSnapshot(NSRect(x: 10, y: 20, width: 900, height: 600))

    /// What `liveManagers()` returns.
    var openManagers: [TabManager] = []
    var resumeIndexes = ProcessDetectedResumeIndexes.cached(restorableAgentIndex: .empty)
    var windowCanClose = false
    var windowCloseSucceeds = true
    var whileLoadingIndexes: () -> Void = {}
    /// Runs once the controller suspends on the store. `windowShell` is called
    /// right before the save, so a task enqueued there runs during the save.
    /// Only the first save is interrupted, unless `interruptsEverySave` is set.
    var whileSaving: (() async -> Void)?
    var interruptsEverySave = false
    /// The save that must fail, counting from 1. A width that is not a number cannot be encoded.
    var failingSave: Int?
    private var saveCount = 0
    private(set) var saveInterruption: Task<Void, Never>?
    private(set) var persistCount = 0
    /// Runs once, the next time the managers are listed.
    var whileListingManagers: (() -> Void)?

    func loadResumeIndexes() async -> ProcessDetectedResumeIndexes {
        await Task.yield()
        whileLoadingIndexes()
        return resumeIndexes
    }

    func canCloseWindow(owning manager: TabManager) -> Bool { windowCanClose }

    func closeWindow(owning manager: TabManager) -> Bool {
        guard windowCloseSucceeds else { return false }
        manager.finalizeAllWorkspacesForWindowClose()
        openManagers.removeAll { $0 === manager }
        return true
    }

    func windowShell(for manager: TabManager, keepingFrame: Bool) -> SessionWindowSnapshot {
        if let whileSaving {
            saveInterruption = Task { await whileSaving() }
            if !interruptsEverySave { self.whileSaving = nil }
        }
        saveCount += 1
        return SessionWindowSnapshot(
            frame: keepingFrame ? Self.frame : nil,
            display: nil,
            tabManager: SessionTabManagerSnapshot(selectedWorkspaceIndex: nil, workspaces: []),
            sidebar: SessionSidebarSnapshot(
                isVisible: true, selection: .tabs, width: saveCount == failingSave ? .nan : 240
            )
        )
    }

    func persistSession(keepingScrollbackOf workspaces: [Workspace]) async -> AppSessionSnapshot? {
        persistCount += 1
        return nil
    }

    func liveManagers() -> [TabManager] {
        let interruption = whileListingManagers
        whileListingManagers = nil
        interruption?()
        return openManagers
    }

    func openWindow(
        _ snapshot: SessionWindowSnapshot, activate: Bool
    ) -> (manager: TabManager, panelIdsByWorkspace: [[UUID: UUID]])? { nil }

    func activate(_ manager: TabManager) {}
}
