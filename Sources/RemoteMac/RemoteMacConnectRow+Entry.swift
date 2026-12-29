import CmuxRemoteMac
import Foundation

extension RemoteMacConnectRow {
    /// Describes a paired host for the Connect window.
    init(entry: RemoteMacHosts.Entry) {
        let state: State
        let actions: Set<Action>
        switch entry.phase {
        case _ where entry.isRemoving:
            (state, actions) = (.removing, [])
        case .idle:
            (state, actions) = (.notConnected, [.connect, .editAddress, .remove])
        case .connecting:
            (state, actions) = (.connecting, [.disconnect, .editAddress, .remove])
        case .connected:
            (state, actions) = (.connected, [.disconnect, .editAddress, .remove])
        case .waiting:
            (state, actions) = (.retrying, [.connect, .disconnect, .editAddress, .remove])
        case .blocked:
            // Also after another key answered. Every attempt checks the key of the Mac that was paired,
            // so trying again or somewhere else is safe. Nothing here accepts another key.
            (state, actions) = (.failed, [.connect, .editAddress, .remove])
        }
        self.init(
            id: entry.id,
            name: entry.host.profile.name,
            address: entry.host.address.display,
            state: state,
            // It stays during the next attempt, so that it can be read and the row keeps its height.
            problem: [.connecting, .retrying, .failed].contains(state) ? entry.failure : nil,
            // The last known list stays after a connection ends, but nothing in it can be opened then.
            sections: state == .connected ? Self.sections(of: entry) : [],
            actions: actions
        )
    }

    private static func sections(of entry: RemoteMacHosts.Entry) -> [Section] {
        guard !entry.workspaces.isEmpty else { return [] }
        return [Section(group: nil, workspaces: entry.workspaces.map { workspace in
            WorkspaceLine(
                id: workspace.id, name: workspace.name,
                terminals: CloudTreeRowContentView.count(entry.terminalCounts[workspace.id] ?? 0)
            )
        })]
    }
}
