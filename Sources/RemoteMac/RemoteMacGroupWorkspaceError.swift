import Foundation

/// Fork: why a host's new workspace isn't here, in words for the user and for scripts. It is for a followed group
/// unless the case says otherwise.
enum RemoteMacGroupWorkspaceError: Error, Equatable, LocalizedError {
    // Nothing was made.

    /// The group's host isn't in the list of paired Macs.
    case notPaired
    /// The same, for a workspace outside every group. The user asked in a view of that host.
    case viewNotPaired
    /// The host isn't connected, so it wasn't asked.
    case away(host: String)
    /// The host has an older dmux, which doesn't take a group from a paired Mac.
    case outdated(host: String)
    /// The host has closed or ungrouped the group since its last list.
    case groupNotFound(host: String)
    /// The host's group follows a third Mac.
    case belongsToAnotherMac(host: String)
    /// The host turned the request down for another reason.
    case refused(host: String)

    // The host may have made it. Asking again could make a second one, so nobody does that by itself.

    /// The connection ended before the answer, or the answer doesn't say whether it was made.
    case unanswered(host: String)
    /// The same, for a workspace outside every group. Nothing opens it later.
    case unansweredOutsideGroups(host: String)
    /// A script has waited long enough.
    case timedOut

    // The host made it.

    /// It isn't open here. `isClosedHere` says that the user closed it, its group or the window meanwhile.
    case notOpened(host: String, isClosedHere: Bool)

    /// Reads what went wrong with the request. The host's own words are never shown.
    ///
    /// The codes that say that nothing was made are those that a host sends before it makes anything.
    ///
    /// - Parameters:
    ///   - error: From a request that may have been sent.
    ///   - host: The host's name.
    init(_ error: any Error, host: String) {
        guard case DeviceLinkError.hostRejected(let code?, _) = error else {
            self = .unanswered(host: host)
            return
        }
        self = switch code {
        case "method_not_allowed": .outdated(host: host)
        case "not_found": .groupNotFound(host: host)
        case "invalid_state": .belongsToAnotherMac(host: host)
        case "invalid_params", "invalid_request", "admission_expired": .refused(host: host)
        // The host may have failed after it made the workspace.
        default: .unanswered(host: host)
        }
    }

    /// Whether it is certain that the host made nothing.
    var madeNothing: Bool {
        switch self {
        case .notPaired, .viewNotPaired, .away, .outdated, .groupNotFound, .belongsToAnotherMac, .refused: true
        case .unanswered, .unansweredOutsideGroups, .timedOut, .notOpened: false
        }
    }

    /// The error code in the answer to a socket command.
    var code: String {
        switch self {
        case .notPaired, .viewNotPaired, .away: "unavailable"
        case .outdated: "unsupported"
        case .groupNotFound: "not_found"
        case .belongsToAnotherMac: "invalid_state"
        case .refused: "refused"
        case .unanswered, .unansweredOutsideGroups: "unknown_result"
        case .timedOut: "timeout"
        case .notOpened: "not_opened"
        }
    }

    var errorDescription: String? {
        switch self {
        case .notPaired:
            String(
                localized: "remoteMac.newWorkspace.notPaired",
                defaultValue: "No workspace was made, because the Mac that this group follows isn't in the list of paired Macs. Pair with it again with File > Connect to Remote dmux Host."
            )
        case .viewNotPaired:
            // As in the view's own terminals.
            String(
                localized: "remoteMac.error.paneNotPaired",
                defaultValue: "This Mac is no longer paired with the Mac of this terminal. Pair again with File > Connect to Remote dmux Host."
            )
        case .away(let host):
            String(
                localized: "remoteMac.newWorkspace.away",
                defaultValue: "No workspace was made, because \(host) isn't connected. Connect with File > Connect to Remote dmux Host, then try again."
            )
        case .outdated(let host):
            String(
                localized: "remoteMac.newWorkspace.outdated",
                defaultValue: "No workspace was made, because the version of dmux on \(host) is too old for this. Update dmux on \(host), then try again."
            )
        case .groupNotFound(let host):
            String(
                localized: "remoteMac.newWorkspace.groupNotFound",
                defaultValue: "No workspace was made, because this group is no longer open on \(host)."
            )
        case .belongsToAnotherMac(let host):
            String(
                localized: "remoteMac.newWorkspace.belongsToAnotherMac",
                defaultValue: "No workspace was made, because the group on \(host) follows another Mac. Make the workspace on that Mac."
            )
        case .refused(let host):
            String(
                localized: "remoteMac.newWorkspace.refused",
                defaultValue: "\(host) refused to make the workspace."
            )
        case .unanswered(let host):
            String(
                localized: "remoteMac.newWorkspace.unanswered",
                defaultValue: "It isn't clear whether \(host) made the workspace. If it did, the workspace opens in this group once \(host) is connected. Check that before you try again."
            )
        case .unansweredOutsideGroups(let host):
            String(
                localized: "remoteMac.newWorkspace.unansweredOutsideGroups",
                defaultValue: "It isn't clear whether \(host) made the workspace. If it did, it is in the list under File > Connect to Remote dmux Host once \(host) is connected. Check that before you try again."
            )
        case .timedOut:
            String(
                localized: "remoteMac.newWorkspace.timedOut",
                defaultValue: "The new workspace isn't here after 30 seconds. The other Mac may have made it. If it did, the workspace opens in this group later. Check that before you try again."
            )
        case .notOpened(let host, _):
            String(
                localized: "remoteMac.newWorkspace.notOpened",
                defaultValue: "The workspace was made on \(host), but it isn't open here."
            )
        }
    }
}
