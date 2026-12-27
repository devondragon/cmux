public import AppKit
import ObjectiveC
public import SwiftUI

/// Keeps a window out of the app's own screenshots and recordings while it shows a secret.
///
/// Agents can ask for those captures over the automation socket, and must not read a pairing code
/// from one. A view with a secret carries the mark:
///
/// ```swift
/// RemoteMacsPairSheet(…).modifier(WindowCaptureProtection())
/// ```
///
/// Every capture then asks ``covers(_:)``, which looks for the mark. Both are here so that they
/// can't come apart.
///
/// The mark is a view in the window, so it goes away together with the secret. The screen can be a
/// little behind that, and a closing sheet leaves its window before the last picture of it does. So a
/// window stays covered for ``afterglow`` after a mark left it or a marked sheet of it ended.
public struct WindowCaptureProtection: ViewModifier {
    /// How long a window stays covered after the secret is gone.
    static let afterglow = Duration.seconds(1)

    @MainActor private static var coveredUntilKey: UInt8 = 0

    private final class Mark: NSView {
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

    private static func keepCovered(_ window: NSWindow) {
        objc_setAssociatedObject(
            window, &coveredUntilKey, ContinuousClock.now + afterglow, .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
    }

    private struct MarkView: NSViewRepresentable {
        func makeNSView(context: Context) -> Mark { Mark() }
        func updateNSView(_ view: Mark, context: Context) {}
    }

    /// Makes the mark, or the check for it.
    public init() {}

    /// Puts the mark behind the view.
    ///
    /// - Parameter content: The view with the secret.
    public func body(content: Content) -> some View {
        content.background(MarkView().accessibilityHidden(true))
    }

    /// Whether a capture of this window could contain a secret.
    ///
    /// Sheets and child windows count too, because they are captured with the window they belong to.
    ///
    /// - Parameter window: The window to capture.
    @MainActor public func covers(_ window: NSWindow) -> Bool {
        covers(window, at: .now)
    }

    /// The same at another time, for tests.
    @MainActor func covers(_ window: NSWindow, at time: ContinuousClock.Instant) -> Bool {
        if let end = objc_getAssociatedObject(window, &Self.coveredUntilKey) as? ContinuousClock.Instant, time < end {
            return true
        }
        var views = [window.contentView].compactMap { $0 }
        while let view = views.popLast() {
            if view is Mark { return true }
            views += view.subviews
        }
        return (window.sheets + (window.childWindows ?? [])).contains { covers($0, at: time) }
    }
}
