import Foundation

/// Fork: what a pane of another Mac shows while no mirror session fills it.
///
/// This is the only place that decides it. Only ``connecting`` shows progress, and only for as long
/// as something is on its way that ends with another notice.
enum DeviceWaitingPaneNotice: Equatable {
    /// The link is dialing, or has just connected and waits for the list of terminals.
    case connecting
    /// Nothing is on its way right now. Retry may help.
    case disconnected
    /// Trying again by itself won't help, for this reason.
    case blocked(String)
    /// The other Mac is there and doesn't have the terminal any more.
    case terminalClosed

    /// - Parameters:
    ///   - phase: What the link to the Mac is doing.
    ///   - list: Whether the list of terminals comes from the current connection.
    ///   - isListed: Whether that list has the pane's terminal.
    init(phase: DeviceLink.Phase, list: DeviceLink.TerminalList, isListed: Bool) {
        switch phase {
        case .connecting:
            self = .connecting
        case .idle, .waiting:
            self = .disconnected
        case .blocked(let failure):
            self = .blocked(failure.message)
        case .connected:
            switch list {
            case .pending: self = .connecting
            // An older list says nothing about now.
            case .failed: self = .disconnected
            // A listed terminal fills the pane right after this. If that fails, Retry has to be there.
            case .current: self = isListed ? .disconnected : .terminalClosed
            }
        }
    }
}
