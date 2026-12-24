import AppKit
import SwiftUI

/// Owns the Open Saved Workspace Group window while it is open.
@MainActor
final class SavedWorkspaceGroupPickerWindowController: ReleasingWindowController {
    private let controller: SavedWorkspaceGroupController
    private let prompts: any SavedWorkspaceGroupPrompting
    private(set) var model: SavedWorkspaceGroupPickerModel?
    /// The window that Current Window means. It can close while the picker is open.
    private weak var target: TabManager?

    /// Where Current Window opens groups. The controller falls back to a new
    /// window when this one has closed.
    var currentWindow: SavedWorkspaceGroupDestination {
        target.map { .window($0) } ?? .newWindow
    }

    init(controller: SavedWorkspaceGroupController, prompts: any SavedWorkspaceGroupPrompting) {
        self.controller = controller
        self.prompts = prompts
        super.init()
    }

    /// Opens the picker, or brings the open one forward, and reads the saved groups.
    ///
    /// - Parameter target: The main window the picker was asked for from.
    /// - Returns: The reload that this starts.
    @discardableResult
    func show(target: TabManager?) -> Task<Void, Never> {
        self.target = target
        showManagedWindow()
        let model = model
        return Task { await model?.reload() }
    }

    override func makeWindow() -> NSWindow {
        let model = SavedWorkspaceGroupPickerModel(controller: controller, prompts: prompts)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 340),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.identifier = NSUserInterfaceItemIdentifier("cmux.openSavedWorkspaceGroup")
        window.title = String(
            localized: "savedWorkspaceGroups.picker.title", defaultValue: "Open Saved Workspace Group"
        )
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        model.window = window
        model.onOpened = { [weak window] in window?.close() }
        window.contentView = NSHostingView(rootView: SavedWorkspaceGroupPickerRootView(
            model: model,
            onCancel: { [weak window] in window?.close() },
            currentWindow: { [weak self] in self?.currentWindow ?? .newWindow }
        ))
        AppDelegate.shared?.applyWindowDecorations(to: window)
        self.model = model
        return window
    }

    override func managedWindowWillClose(_ window: NSWindow) {
        model = nil
        target = nil
    }
}
