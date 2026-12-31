import Foundation

/// Fork: the errors of ``RemoteMacHosts``.
extension RemoteMacHosts {
    /// What can be wrong besides the connection itself.
    enum Failure: Error, Equatable, LocalizedError {
        case invalidAddress
        /// The host closed the workspace in the meantime.
        case workspaceNotFound
        /// The host closed or ungrouped the group in the meantime.
        case groupNotFound
        /// There was no window, and the app couldn't make one.
        case noWindow
        /// This Mac is still telling a host that it was removed.
        case removalInProgress

        var errorDescription: String? {
            switch self {
            case .invalidAddress:
                String(
                    localized: "remoteMac.error.invalidAddress",
                    defaultValue: "Enter a host name or an IP address, such as studio.local."
                )
            case .workspaceNotFound:
                String(
                    localized: "remoteMac.error.workspaceNotFound",
                    defaultValue: "This workspace is no longer open on the other Mac."
                )
            case .groupNotFound:
                String(
                    localized: "remoteMac.error.groupNotFound",
                    defaultValue: "This group is no longer open on the other Mac."
                )
            case .noWindow:
                String(
                    localized: "remoteMac.error.noWindow",
                    defaultValue: "dmux couldn't open a window. Open one with File > New Window, then try again."
                )
            case .removalInProgress:
                String(
                    localized: "remoteMac.error.removalInProgress",
                    defaultValue: "A pairing is still being removed. Wait a few seconds, then pair again with a new code."
                )
            }
        }
    }
}
