import AppKit

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The app's windows. A test can pretend that there is none, which the test app never comes to by itself.
@MainActor
final class RemoteMacTestWindows: RemoteMacWindows {
    /// Whether only windows that were made here count.
    var isEmpty = false
    /// Whether the app fails to make one.
    var cannotMake = false
    /// Whether the user went on to another window or app. The test app is never the active one, so the real check
    /// would always say so.
    var isUserElsewhere = false
    private(set) var made: [TabManager] = []
    /// The last window that was made.
    private(set) weak var window: NSWindow?
    private(set) var closed: [TabManager] = []
    private let app = RemoteMacAppWindows()

    var preferred: TabManager? {
        isEmpty ? made.last { manager in !closed.contains { $0 === manager } } : app.preferred
    }

    func make() -> (manager: TabManager, window: NSWindow?)? {
        guard !cannotMake, let new = app.make() else { return nil }
        made.append(new.manager)
        window = new.window
        return new
    }

    /// Tells the app what macOS tells it when the user clicks into the last window that was made. The windows
    /// of the test app never become key by themselves.
    func use() {
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    }

    func close(_ manager: TabManager) {
        closed.append(manager)
        app.close(manager)
    }
}
