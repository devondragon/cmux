import AppKit
import CmuxSettings

extension AppDelegate {
    /// Describes what closing this window by hand means for its saved groups, or
    /// returns `nil` if it is not an open main window.
    func savedGroupWindowClose(of window: NSWindow) -> SavedWorkspaceGroupWindowClose? {
        let routes = mainWindowSessionPersistenceRoutes()
        guard let manager = routes.first(where: { $0.window === window })?.tabManager else { return nil }
        return savedWorkspaceGroupController.saver.windowCloseReview(of: manager, isLastWindow: routes.count == 1)
    }

    /// Asks before a window with a saved group closes, if that would stop
    /// something or a workspace cannot be saved.
    ///
    /// It does not ask for the last window. Closing that one quits the app, which
    /// has its own question.
    ///
    /// - Parameter windowIdsWithoutHistory: The windows whose close records no
    ///   history. They close because the shell of their last tab ended, so only
    ///   their Dock can still be busy, and nothing goes to Recently Closed.
    /// - Returns: The answer, or `nil` if there was nothing to ask.
    func confirmClosingSavedGroups(in window: NSWindow, windowIdsWithoutHistory: Set<UUID>) -> Bool? {
        guard !isTerminatingApp, !hasCommittedMainWindowClose(window) else { return nil }
        #if DEBUG
        // Nobody could answer the dialog in a test. The handler exists only in debug builds.
        if isRunningUnderXCTest(ProcessInfo.processInfo.environment),
           debugCloseMainWindowConfirmationHandler == nil { return nil }
        #endif
        let routes = mainWindowSessionPersistenceRoutes()
        guard routes.count > 1, let route = routes.first(where: { $0.window === window }) else { return nil }
        let review = savedWorkspaceGroupController.saver.windowCloseReview(of: route.tabManager, isLastWindow: false)
        guard review.hasSavedGroups else { return nil }
        let recordsHistory = !windowIdsWithoutHistory.contains(route.windowId)
        let dockIsBusy = existingWindowDock(for: route.tabManager)?.needsConfirmClose() == true
        // The same rule as the Close Window command.
        let isBusy = recordsHistory
            ? route.tabManager.shouldConfirmWindowClose(windowDockNeedsConfirmation: dockIsBusy) : dockIsBusy
        let warning = recordsHistory ? review.warning : nil
        guard isBusy || warning != nil else { return nil }
        return confirmCloseMainWindow(
            window,
            warningDefaults: route.tabManager.closeTabWarningDefaults,
            dontAskAgain: warning == nil ? [.window, .safety] : [],
            savedGroupsWarning: warning
        )
    }

    /// Saves the groups of a window that is closing, and adds the rest to Recently Closed after that.
    ///
    /// - Parameters:
    ///   - snapshot: The window as it was just captured, with scrollback.
    ///   - agentIndex: The agents that the capture was made with.
    func recordClosedWindow(
        _ snapshot: SessionWindowSnapshot, windowId: UUID, tabManager: TabManager,
        agentIndex: RestorableAgentSessionIndex
    ) {
        let closedAt = Date()
        savedWorkspaceGroupController.saver.windowWillClose(
            snapshot, manager: tabManager, agentIndex: agentIndex
        ) { window in
            guard let window else { return }
            ClosedItemHistoryStore.shared.push(ClosedItemHistoryRecord(
                closedAt: closedAt,
                entry: .window(ClosedWindowHistoryEntry(
                    windowId: windowId,
                    snapshot: window,
                    workspaceIds: window.tabManager.workspaces.compactMap(\.workspaceId)
                ))
            ))
        }
    }

    /// Waits a short time for saved groups that are still being written, and
    /// then writes Recently Closed, which gets its entries after those writes.
    ///
    /// Call it after the session was saved with ``SavedWorkspaceGroupCaptureSource/quit``.
    /// A write that takes longer than `limit` leaves the earlier copy.
    ///
    /// - Parameter stillExits: Asked after the wait. If the app goes on after
    ///   all, windows that are still being written get their entries as usual.
    func finishSavedGroupsBeforeExit(
        within limit: Duration = .seconds(2), stillExits: @MainActor () -> Bool = { true }
    ) async {
        let saver = savedWorkspaceGroupController.saver
        _ = await saver.queue.waitForAll(within: limit)
        guard stillExits() else { return }
        saver.recordUnfinishedWindowCloses()
        ClosedItemHistoryStore.shared.flushPendingSaves()
    }
}
