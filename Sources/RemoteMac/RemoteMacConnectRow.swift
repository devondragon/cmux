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

    /// One of the host's workspaces, listed while the host is selected and connected.
    struct WorkspaceLine: Identifiable, Equatable {
        let id: String
        let name: String
        /// How many terminals it has, for example "3 terminals".
        let terminals: String
    }

    let id: RemoteMacID
    let name: String
    let address: String
    let state: State
    /// Why there is no connection, or nil.
    let problem: String?
    let workspaces: [WorkspaceLine]
    /// What the user can do with this host now.
    let actions: Set<Action>
}
