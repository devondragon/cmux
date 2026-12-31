import AppKit

/// Fork: says when the user may have come to another window: one became the key window, or the app became active.
@MainActor
final class RemoteMacWindowArrivals: NSObject {
    private let onArrival: @MainActor () -> Void

    init(onArrival: @escaping @MainActor () -> Void) {
        self.onArrival = onArrival
        super.init()
        for name in [NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(userMayHaveArrived), name: name, object: nil)
        }
    }

    @objc private func userMayHaveArrived() { onArrival() }
}
