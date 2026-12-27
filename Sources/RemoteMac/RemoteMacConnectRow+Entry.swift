import CmuxRemoteMac
import Foundation

extension RemoteMacConnectRow {
    /// Describes a paired host for the Connect window.
    init(entry: RemoteMacHosts.Entry, isRemoving: Bool) {
        let state: State
        let actions: Set<Action>
        switch entry.phase {
        case _ where isRemoving:
            (state, actions) = (.removing, [])
        case .idle:
            (state, actions) = (.notConnected, [.connect, .editAddress, .remove])
        case .connecting:
            (state, actions) = (.connecting, [.disconnect, .editAddress, .remove])
        case .connected:
            (state, actions) = (.connected, [.disconnect, .editAddress, .remove])
        case .waiting:
            (state, actions) = (.retrying, [.connect, .disconnect, .editAddress, .remove])
        case .blocked(let failure) where failure.isDifferentKey:
            // Another Mac answers there. There is no way to go on with it.
            (state, actions) = (.failed, [.remove])
        case .blocked:
            (state, actions) = (.failed, [.connect, .editAddress, .remove])
        }
        self.init(
            id: entry.id,
            name: entry.host.profile.name,
            address: entry.host.address.display,
            state: state,
            problem: state == .retrying || state == .failed ? entry.failure : nil,
            // The last known list stays after a connection ends, but nothing in it can be opened then.
            workspaces: state != .connected ? [] : entry.workspaces.map { workspace in
                WorkspaceLine(
                    id: workspace.id, name: workspace.name,
                    terminals: CloudTreeRowContentView.count(entry.terminalCounts[workspace.id] ?? 0)
                )
            },
            actions: actions
        )
    }
}
