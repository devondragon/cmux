import AppKit
import SwiftUI

@MainActor
final class SudoApprovalWindowController: NSWindowController, NSWindowDelegate {
    private let didClose: @MainActor () -> Void
    private let hostingController: NSHostingController<SudoApprovalReviewView>

    init(
        presentation: SudoApprovalPresentation,
        approve: @MainActor @Sendable @escaping () async -> Void,
        deny: @MainActor @Sendable @escaping () async -> Void,
        didClose: @MainActor @escaping () -> Void
    ) {
        self.didClose = didClose
        hostingController = NSHostingController(
            rootView: SudoApprovalReviewView(
                presentation: presentation,
                approve: approve,
                deny: deny
            )
        )
        let window = NSWindow(contentViewController: hostingController)
        window.identifier = NSUserInterfaceItemIdentifier("cmux.sudo.approval")
        window.title = presentation.windowTitle
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 720, height: 560))
        window.contentMinSize = NSSize(width: 680, height: 520)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(
        presentation: SudoApprovalPresentation,
        approve: @MainActor @Sendable @escaping () async -> Void,
        deny: @MainActor @Sendable @escaping () async -> Void
    ) {
        hostingController.rootView = SudoApprovalReviewView(
            presentation: presentation,
            approve: approve,
            deny: deny
        )
        window?.title = presentation.windowTitle
    }

    func present() {
        guard let window else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        if !window.isVisible {
            window.center()
        }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        close()
    }

    /// Fork: closing the window without a choice denies the request, so the command doesn't
    /// wait for its timeout. AppKit asks this only when the user closes the window, not when
    /// the app does. The window goes away like after Deny, when the request is settled.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let review = hostingController.rootView
        guard review.presentation.canDecide else { return true }
        Task { await review.deny() }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        didClose()
    }
}
