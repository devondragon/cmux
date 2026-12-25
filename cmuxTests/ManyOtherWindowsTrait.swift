import AppKit
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Runs a test beside more main windows than a session holds, as in a run of
/// the whole suite, where earlier tests leave theirs open.
///
/// A session has the key window and then the windows whose ids sort first. The
/// ids here sort before random ones, so a window with a random id is not in it.
/// Use this after `.exclusiveAppContext`, and give the window that must be in
/// the session an id from ``Foundation/UUID/ofWindowInEverySession()``.
struct ManyOtherWindowsTrait: TestTrait, TestScoping {
    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        let windows = try await open()
        do {
            try await function()
        } catch {
            await close(windows)
            throw error
        }
        await close(windows)
    }

    @MainActor
    private func open() throws -> [UUID: NSWindow] {
        let app = try #require(AppDelegate.shared)
        var windows: [UUID: NSWindow] = [:]
        for _ in 0...SessionPersistencePolicy.maxWindowsPerSnapshot {
            // Never shown. Without a window, the app would drop the context.
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 500, height: 320),
                styleMask: [.titled], backing: .buffered, defer: true
            )
            window.isReleasedWhenClosed = false
            let id = UUID.starting(with: [0, 0, 0, 0, 0, 0, 0, 1])
            app.registerMainWindowContextForTesting(
                windowId: id, tabManager: TabManager(autoWelcomeIfNeeded: false), window: window
            )
            windows[id] = window
        }
        return windows
    }

    @MainActor
    private func close(_ windows: [UUID: NSWindow]) {
        for (id, window) in windows {
            let manager = AppDelegate.shared?.tabManagerFor(windowId: id)
            AppDelegate.shared?.unregisterMainWindowContextForTesting(windowId: id)
            // The first call leaves a route that can be recovered.
            AppDelegate.shared?.unregisterMainWindowContextForTesting(windowId: id)
            manager?.tabs.forEach { $0.teardownAllPanels() }
            window.close()
        }
    }
}

extension Trait where Self == ManyOtherWindowsTrait {
    static var besideManyOtherWindows: Self { Self() }
}

extension UUID {
    /// A new id that sorts before those of all other windows, so that the
    /// session has the window however many are open.
    static func ofWindowInEverySession() -> UUID { starting(with: [0, 0, 0, 0, 0, 0, 0, 0]) }

    /// A new id that starts with these 8 bytes.
    fileprivate static func starting(with start: [UInt8]) -> UUID {
        let end = UUID().uuid
        return UUID(uuid: (
            start[0], start[1], start[2], start[3], start[4], start[5], start[6], start[7],
            end.8, end.9, end.10, end.11, end.12, end.13, end.14, end.15
        ))
    }
}
