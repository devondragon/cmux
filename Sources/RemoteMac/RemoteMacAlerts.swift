import AppKit

/// Fork: alerts on a main window, for notices that arrive while nothing else shows them.
@MainActor
struct RemoteMacAlerts: RemoteMacAlerting {
    /// Finds the window for the next alert.
    var window: @MainActor () -> NSWindow? = { NSApp.cmuxMainWindowForModalPresentation() }

    private var freeWindow: NSWindow? {
        window().flatMap { $0.attachedSheet == nil ? $0 : nil }
    }

    func waitUntilPossible() async {
        let (changes, change) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        // A window gets free, or appears.
        let names = [
            NSWindow.didEndSheetNotification, NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
            NSWindow.didChangeOcclusionStateNotification,
        ]
        let observers = names.map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil) { _ in change.yield() }
        }
        defer { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
        var changed = changes.makeAsyncIterator()
        while !Task.isCancelled, freeWindow == nil { await changed.next() }
    }

    func show(_ text: String) async -> Bool {
        guard !Task.isCancelled, let window = freeWindow else { return false }
        let alert = NSAlert()
        alert.messageText = String(localized: "settings.section.remoteMacs", defaultValue: "Remote Macs")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "common.ok", defaultValue: "OK"))
        CmuxAlertContent.scrollingAll(text).apply(to: alert, presentingWindow: window)
        // Also ends when the window closes.
        let sheet = SavedWorkspaceGroupSheet(alert: alert, host: window)
        let response = await withTaskCancellationHandler {
            await sheet.run()
        } onCancel: {
            Task { @MainActor in window.endSheet(alert.window, returnCode: .cancel) }
        }
        return response == .alertFirstButtonReturn
    }
}
