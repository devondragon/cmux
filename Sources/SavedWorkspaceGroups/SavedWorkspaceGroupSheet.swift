import AppKit

/// Shows one alert as a sheet and answers exactly once.
///
/// The socket and the CLI can close a window while its sheet is up. The sheet
/// then answers as if the user had canceled, whether or not AppKit calls the
/// sheet's completion handler.
@MainActor
final class SavedWorkspaceGroupSheet {
    private let alert: NSAlert
    private let host: NSWindow
    private var continuation: CheckedContinuation<NSApplication.ModalResponse, Never>?
    private var closeObserver: (any NSObjectProtocol)?

    init(alert: NSAlert, host: NSWindow) {
        self.alert = alert
        self.host = host
    }

    /// Shows the sheet and waits for its answer. Call this once.
    ///
    /// - Returns: The button the user chose, or `.cancel` when the window closed.
    func run() async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            // Without a queue, the block runs on the thread that posts, and
            // AppKit closes windows on the main thread.
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: host, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.hostWillClose() }
            }
            alert.beginSheetModal(for: host) { self.finish($0) }
        }
    }

    private func hostWillClose() {
        host.endSheet(alert.window, returnCode: .cancel)
        finish(.cancel)
    }

    private func finish(_ response: NSApplication.ModalResponse) {
        guard let continuation else { return }
        self.continuation = nil
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        continuation.resume(returning: response)
    }
}
