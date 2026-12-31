import AppKit

/// Fork: the windows in which the workspaces of paired hosts open.
@MainActor
protocol RemoteMacWindows {
    /// The window where a new workspace opens, or nil when there is none.
    var preferred: TabManager? { get }
    /// Whether the user went on to a terminal window or another app since they asked for something in the Connect
    /// window. Then no window comes to the front.
    var isUserElsewhere: Bool { get }
    /// Makes a window behind the one in use. Like every new window, it starts with one local workspace.
    func make() -> (manager: TabManager, window: NSWindow?)?
    /// Closes a window without asking. It doesn't go into Recently Closed.
    func close(_ manager: TabManager)
}
