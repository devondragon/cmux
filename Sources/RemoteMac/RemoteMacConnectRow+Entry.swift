import CmuxRemoteMac
import CmuxSurfaceCatalogModel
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

    /// Keeps the host's order. A group stands where its first workspace does and has all of its workspaces.
    private static func sections(of entry: RemoteMacHosts.Entry) -> [Section] {
        var sections: [Section] = []
        var places: [String: Int] = [:]
        for workspace in entry.workspaces {
            let line = WorkspaceLine(
                id: workspace.id, name: shownName(of: workspace),
                terminals: CloudTreeRowContentView.count(entry.terminalCounts[workspace.id] ?? 0)
            )
            let group = entry.groups[workspace.id]
            if let group, let place = places[group.id] {
                sections[place].workspaces.append(line)
            } else if group == nil, let last = sections.last, last.group == nil {
                sections[sections.count - 1].workspaces.append(line)
            } else {
                if let group { places[group.id] = sections.count }
                sections.append(Section(group: group, workspaces: [line]))
            }
        }
        return sections
    }

    /// A workspace is listed even when its name has nothing to see, because it can be opened.
    private static func shownName(of workspace: SurfaceRemoteWorkspace) -> String {
        let name = RemoteMacNameCleaner.workspaces.clean(workspace.name)
        guard name.isEmpty else { return name }
        return String(localized: "menu.history.untitledWorkspace", defaultValue: "Untitled Workspace")
    }
}
