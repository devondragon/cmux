import AppKit

/// Fork: the app's own windows.
struct RemoteMacAppWindows: RemoteMacWindows {
    var preferred: TabManager? {
        AppDelegate.shared?.preferredMainWindowContextForWorkspaceCreation(debugSource: "remoteMac.open")?.tabManager
    }

    var isUserElsewhere: Bool { Self.isUserElsewhere(isAppActive: NSApp.isActive, keyWindow: NSApp.keyWindow) }

    static func isUserElsewhere(isAppActive: Bool, keyWindow: NSWindow?) -> Bool {
        guard isAppActive, let keyWindow else { return true }
        return AppDelegate.shared?.contextForMainTerminalWindow(keyWindow) != nil
    }

    func make() -> (manager: TabManager, window: NSWindow?)? {
        guard let app = AppDelegate.shared else { return nil }
        let front = NSApp.keyWindow
        let id = app.createMainWindow(shouldActivate: false)
        // A new window comes up in front, and would cover the Connect window with its progress and notices.
        (front?.sheetParent ?? front)?.orderFront(nil)
        return app.tabManagerFor(windowId: id).map { ($0, app.mainWindow(for: id)) }
    }

    func close(_ manager: TabManager) {
        guard let app = AppDelegate.shared, let id = app.windowId(for: manager) else { return }
        _ = app.closeMainWindow(windowId: id, recordHistory: false)
    }
}
