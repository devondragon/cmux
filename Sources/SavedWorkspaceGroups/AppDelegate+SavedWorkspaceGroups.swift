import CmuxWorkspaces
import Foundation

extension AppDelegate {
    /// The folder that holds saved workspace groups, one per bundle id.
    ///
    /// Under automated tests it is a new temporary folder, so tests never touch
    /// the user's saved groups.
    nonisolated static func savedWorkspaceGroupsDirectory(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        appSupportDirectory: URL = .applicationSupportDirectory,
        isRunningUnderAutomatedTests: Bool = SessionRestorePolicy.isRunningUnderAutomatedTests()
    ) -> URL {
        if isRunningUnderAutomatedTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("cmux-saved-workspace-groups-\(UUID().uuidString)", isDirectory: true)
        }
        // The same bundle id rule as ClosedItemHistoryStore.defaultHistoryFileURL.
        let trimmed = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let safeBundleId = (trimmed.isEmpty ? "com.cmuxterm.app" : trimmed).replacingOccurrences(
            of: "[^A-Za-z0-9._-]",
            with: "_",
            options: .regularExpression
        )
        return appSupportDirectory
            .appendingPathComponent("cmux", isDirectory: true)
            .appendingPathComponent("saved-workspace-groups-\(safeBundleId)", isDirectory: true)
    }
}

extension AppDelegate: SavedWorkspaceGroupHosting {
    func loadResumeIndexes() async -> ProcessDetectedResumeIndexes {
        let fresh = await ProcessDetectedResumeIndexes.loadFreshWithDeadline(
            ttyDeviceBindings: currentSurfaceTTYDeviceBindings(),
            processSnapshotService: processSnapshotService
        )
        return fresh ?? ProcessDetectedResumeIndexes.cached(
            restorableAgentIndex: SharedLiveAgentIndex.shared.index ?? .empty
        )
    }

    func canCloseWindow(owning manager: TabManager) -> Bool {
        guard windowId(for: manager) != nil,
              existingWindowDock(for: manager)?.panels.isEmpty ?? true else {
            return false
        }
        return mainWindowRouteSnapshots().contains { $0.tabManager !== manager && $0.window != nil }
    }

    func closeWindow(owning manager: TabManager) -> Bool {
        guard let windowId = windowId(for: manager) else { return false }
        return closeMainWindow(windowId: windowId, recordHistory: false)
    }

    func windowShell(for manager: TabManager, keepingFrame: Bool) -> SessionWindowSnapshot {
        let context = mainWindowContext(for: manager)
        let window = keepingFrame ? context.flatMap { $0.window ?? windowForMainWindowId($0.windowId) } : nil
        if let window {
            captureWindowConfigFrame(window, reason: "savedWorkspaceGroup")
        }
        return SessionWindowSnapshot(
            windowId: context?.windowId,
            frame: window.map { SessionRectSnapshot($0.frame) },
            display: displaySnapshot(for: window),
            tabManager: SessionTabManagerSnapshot(selectedWorkspaceIndex: nil, workspaces: []),
            sidebar: context.map { sessionSidebarSnapshot(for: $0) }
                ?? SessionSidebarSnapshot(isVisible: true, selection: .tabs, width: nil),
            configFrames: keepingFrame ? context.flatMap { windowConfigFrames[$0.windowId]?.entries } : nil
        )
    }

    func persistSession(keepingScrollbackOf workspaces: [Workspace]) async -> AppSessionSnapshot? {
        // Without a coordinator this launch keeps no checkpoints at all.
        var keepsScrollback = true
        if let coordinator = sessionScrollbackCheckpointCoordinator, let store = sessionScrollbackCheckpointStore() {
            // A checkpoint planned before these workspaces opened deletes the files of
            // every panel it does not know. It takes a few main-queue turns.
            while coordinator.isCheckpointInFlight {
                await withCheckedContinuation { continuation in
                    DispatchQueue.main.async { continuation.resume() }
                }
            }
            keepsScrollback = await SavedWorkspaceGroupScrollbackCheckpoint(
                store: store, queue: sessionScrollbackCheckpointQueue
            ).write(workspaces)
        }
        let session = await persistSessionForSavedGroups()
        return keepsScrollback ? session : nil
    }

    func liveManagers() -> [TabManager] {
        liveWorkspaceIdentityTabManagers()
    }

    func openWindow(
        _ snapshot: SessionWindowSnapshot, activate: Bool
    ) -> (manager: TabManager, panelIdsByWorkspace: [[UUID: UUID]])? {
        var opened: (manager: TabManager, panelIdsByWorkspace: [[UUID: UUID]])?
        createMainWindow(
            sessionWindowSnapshot: snapshot,
            shouldActivate: activate,
            remapClosedPanelHistoryFromSessionSnapshot: false,
            excludingStableIdentitiesFromSessionSnapshot: liveStableIdentitySet(),
            excludingWorkspaceIdsFromSessionSnapshot: liveWorkspaceIdSet(),
            restoredSessionSnapshotHandler: { panelIds, manager in opened = (manager, panelIds) }
        )
        return opened
    }

    func activate(_ manager: TabManager) {
        guard let windowId = windowId(for: manager) else { return }
        _ = focusMainWindow(windowId: windowId)
    }
}
