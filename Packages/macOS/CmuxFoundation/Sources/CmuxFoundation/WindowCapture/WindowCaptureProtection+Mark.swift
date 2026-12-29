import AppKit

extension WindowCaptureProtection {
    /// The view that ``WindowCaptureProtection/covers(_:)`` looks for.
    final class Mark: NSView {
        init() {
            super.init(frame: .zero)
            NotificationCenter.default.addObserver(
                self, selector: #selector(sheetDidEnd), name: NSWindow.didEndSheetNotification, object: nil
            )
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            guard let window, window !== newWindow else { return }
            WindowCaptureProtection.keepCovered(window)
            if let parent = window.sheetParent { WindowCaptureProtection.keepCovered(parent) }
        }

        /// The sheet doesn't know its parent any more. If it was another sheet that ended, its parent
        /// is covered for a moment too, which does no harm.
        @objc private func sheetDidEnd(_ notification: Notification) {
            guard let parent = notification.object as? NSWindow, let window, window !== parent,
                  window.sheetParent == nil || window.sheetParent === parent else { return }
            WindowCaptureProtection.keepCovered(parent)
        }
    }
}
