import CmuxRemoteMac
import Foundation

/// Fork: one paired host as the Connect window shows it.
struct RemoteMacConnectRow: Identifiable, Equatable {
    enum State: Equatable {
        case notConnected
        case connecting
        case connected
        /// The last attempt failed, and the next one follows by itself.
        case retrying
        /// The link gave up.
        case failed
        case removing
    }

    enum Action: CaseIterable {
        case connect, disconnect, editAddress, remove
    }

    /// One of the host's workspaces, listed while the host is connected.
    struct WorkspaceLine: Identifiable, Equatable {
        /// As the host sent it.
        let id: String
        /// The name to show.
        let name: String
        /// How many terminals it has, for example "3 terminals".
        let terminals: String
    }

    /// Workspaces that are listed together.
    struct Section: Equatable {
        /// The group whose name is above them, or nil for workspaces without a heading.
        let group: RemoteMacWorkspaceGroup?
        var workspaces: [WorkspaceLine]

        /// For example "3 workspaces".
        var workspaceCount: String {
            String(localized: "savedWorkspaceGroups.picker.workspaceCount", defaultValue: "\(workspaces.count) workspaces")
        }
    }

    let id: RemoteMacID
    let name: String
    let address: String
    let state: State
    /// Why there is no connection, or nil.
    let problem: String?
    /// The workspaces in the order in which they are listed. Empty unless the host is connected.
    let sections: [Section]
    /// What the user can do with this host now.
    let actions: Set<Action>

    var workspaces: [WorkspaceLine] { sections.flatMap(\.workspaces) }
}
