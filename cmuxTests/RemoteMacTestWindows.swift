import Foundation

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
    private(set) var made: [TabManager] = []
    private(set) var closed: [TabManager] = []
    private let app = RemoteMacAppWindows()

    var preferred: TabManager? {
        isEmpty ? made.last { manager in !closed.contains { $0 === manager } } : app.preferred
    }

    func make() -> TabManager? {
        guard let manager = app.make() else { return nil }
        made.append(manager)
        return manager
    }

    func close(_ manager: TabManager) {
        closed.append(manager)
        app.close(manager)
    }
}
