import AppKit
import SwiftUI

/// Fork: owns the window that connects to paired hosts while it is open.
@MainActor
final class RemoteMacConnectWindowController: ReleasingWindowController {
    static let identifier = NSUserInterfaceItemIdentifier("cmux.connectRemoteMac")

    private let hosts: any RemoteMacHostList
    private(set) var model: RemoteMacConnectModel?
    /// The model of a closed window that is still opening a workspace or a group, or that has yet to say what
    /// failed. The next window takes it over, and doesn't let anything else open meanwhile.
    private var busyModel: RemoteMacConnectModel?

    init(hosts: any RemoteMacHostList) {
        self.hosts = hosts
        super.init()
    }

    /// Opens the window, or brings the open one forward, and reads the paired hosts.
    ///
    /// - Returns: The reload that this starts.
    @discardableResult
    func show() -> Task<Void, Never> {
        showManagedWindow()
        let model = model
        return Task { await model?.reload() }
    }

    override func makeWindow() -> NSWindow {
        let model = busyModel ?? RemoteMacConnectModel(hosts: hosts)
        busyModel = nil
        model.onOpeningEnded = {}
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 340),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.identifier = Self.identifier
        window.title = String(localized: "remoteMac.connect.title", defaultValue: "Connect to Remote dmux Host")
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        model.onOpened = { [weak window] in window?.close() }
        window.contentView = NSHostingView(rootView: RemoteMacConnectRootView(
            model: model, onClose: { [weak window] in window?.close() }
        ))
        AppDelegate.shared?.applyWindowDecorations(to: window)
        self.model = model
        hosts.notices.beginShowing()
        return window
    }

    override func managedWindowWillClose(_ window: NSWindow) {
        // Without this, an attempt to pair would go on with the code.
        model?.windowWillClose()
        if let model, model.isOpening { keepUntilOpened(model) }
        model = nil
        hosts.notices.endShowing()
    }

    private func keepUntilOpened(_ model: RemoteMacConnectModel) {
        busyModel = model
        model.onOpeningEnded = { [weak self, weak model] in
            if model?.hasOpeningProblem == false { self?.busyModel = nil }
        }
    }
}
