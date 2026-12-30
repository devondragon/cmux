import AppKit
import CmuxRemoteMac
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: when paired Macs may connect after a launch, and that nobody may while the app quits.
@MainActor
@Suite(.serialized, .exclusiveAppContext, .timeLimit(.minutes(1)))
final class StartupRestoreGateTests {
    private let previousApp = AppDelegate.shared
    private let previousManager = TerminalController.shared.activeTabManagerForCallerNotification()
    /// An app that has just been launched.
    private let app = AppDelegate()

    init() {
        AppDelegate.shared = app
    }

    private func tearDown() {
        for context in app.mainWindowContexts.values {
            app.unregisterMainWindowContextForTesting(windowId: context.windowId)
        }
        TerminalController.shared.setActiveTabManager(previousManager)
        AppDelegate.shared = previousApp
    }

    /// Adds a window as SwiftUI does. The app looks at the state of the restore each time.
    private func registerWindow() -> NSWindow {
        let id = UUID()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 320), styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmux.main.\(id.uuidString)")
        app.registerMainWindow(
            window, windowId: id, tabManager: TabManager(autoWelcomeIfNeeded: false), sidebarState: SidebarState(),
            sidebarSelectionState: SidebarSelectionState(), fileExplorerState: FileExplorerState()
        )
        return window
    }

    @Test func everyoneWaitsUntilItOpens() async {
        let gate = StartupRestoreGate()
        var passed = 0
        let (arrivals, arrival) = AsyncStream<Void>.makeStream()
        let waiting = (0..<2).map { _ in
            Task {
                arrival.yield()
                await gate.wait()
                passed += 1
            }
        }
        var arrived = arrivals.makeAsyncIterator()
        for _ in waiting { await arrived.next() }
        #expect(!gate.isOpen)
        #expect(passed == 0)

        gate.open()
        gate.open()
        for task in waiting { await task.value }
        #expect(gate.isOpen)
        #expect(passed == 2)
        // It stays open, also for whoever comes later.
        await gate.wait()
    }

    @Test func itOpensOnlyWhenNoRestoreIsLeft() {
        defer { tearDown() }
        for (isDecided, isApplying) in [(false, false), (false, true), (true, true)] {
            app.didAttemptStartupSessionRestore = isDecided
            app.isApplyingSessionRestore = isApplying
            app.openStartupRestoreGateIfRestored()
            #expect(!app.startupRestoreGate.isOpen, "decided \(isDecided), applying \(isApplying)")
        }
        app.isApplyingSessionRestore = false
        app.openStartupRestoreGateIfRestored()
        #expect(app.startupRestoreGate.isOpen)
    }

    /// The first window has its workspaces, and the others come in a later turn of the main queue.
    @Test func aWindowThatComesDuringTheRestoreDoesNotOpenIt() {
        defer { tearDown() }
        app.didAttemptStartupSessionRestore = true
        app.isApplyingSessionRestore = true
        let early = registerWindow()
        #expect(!app.startupRestoreGate.isOpen)
        early.close()

        // Without anything to restore, the first window is all there is to wait for.
        app.isApplyingSessionRestore = false
        let first = registerWindow()
        #expect(app.startupRestoreGate.isOpen)
        first.close()
    }

    @Test func aRestoreOpensItAtItsEnd() throws {
        defer { tearDown() }
        let id = UUID()
        let session = AppSessionSnapshot(
            version: SessionSnapshotSchema.currentVersion, createdAt: 1,
            windows: [SessionWindowSnapshot(
                windowId: id, frame: nil, display: nil,
                tabManager: TabManager(autoWelcomeIfNeeded: false).sessionSnapshot(includeScrollback: false),
                sidebar: SessionSidebarSnapshot(isVisible: true, selection: .tabs, width: nil)
            )]
        )
        #expect(!app.startupRestoreGate.isOpen)
        #expect(app.restorePreviousSessionSnapshot(session, shouldActivate: false))
        #expect(app.startupRestoreGate.isOpen)
        let window = try #require(app.mainWindow(for: id))
        window.animationBehavior = .none
        window.orderOut(nil)
        window.close()
    }

    /// Opening a folder or a link at launch cancels the restore.
    @Test func aCanceledRestoreOpensIt() {
        defer { tearDown() }
        app.prepareForExplicitOpenIntentAtStartup()
        #expect(app.startupRestoreGate.isOpen)
    }

    /// Nothing opens or closes for a paired Mac before every window is back. A workspace that isn't back yet would
    /// count as closed by the user.
    @Test func theFollowedGroupsWaitUntilItOpens() async throws {
        defer { tearDown() }
        let host = try #require(RemoteMacID(hex: String(repeating: "ab", count: 32)))
        var hasRun = false
        let turn = app.remoteMacController.hosts.follower.turns.add(for: host) { hasRun = true }
        for _ in 0..<50 { await Task.yield() }
        #expect(!hasRun)
        app.prepareForExplicitOpenIntentAtStartup()
        try await turn.value
        #expect(hasRun)
    }

    @Test func theHostHearsAboutAQuitAndItsEnd() {
        defer { tearDown() }
        #expect(!app.remoteMacController.host.isQuitting)
        app.isTerminatingApp = true
        #expect(app.remoteMacController.host.isQuitting)
        app.isTerminatingApp = false
        #expect(!app.remoteMacController.host.isQuitting)
    }
}
