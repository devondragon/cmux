public import AppKit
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
/// can't come apart. The mark is a view in the window, so it goes away together with the secret.
public struct WindowCaptureProtection: ViewModifier {
    private final class Mark: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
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
        var views = [window.contentView].compactMap { $0 }
        while let view = views.popLast() {
            if view is Mark { return true }
            views += view.subviews
        }
        return (window.sheets + (window.childWindows ?? [])).contains(where: covers)
    }
}
