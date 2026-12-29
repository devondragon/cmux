import CmuxRemoteMac
import SwiftUI

/// Fork: the paired hosts, the workspaces of the connected ones, and the buttons.
///
/// It takes plain values, so it can be rendered without the app. Names come from other Macs, so
/// they are always shown verbatim.
struct RemoteMacConnectView: View {
    let rows: [RemoteMacConnectRow]
    let hasLoaded: Bool
    let pairingsProblem: String?
    let notices: [RemoteMacNotice]
    /// Whether a workspace or a group is being opened. Then no other one can be.
    let isOpening: Bool
    /// The group that is being opened, and how far it is.
    let openingGroup: RemoteMacGroupProgress?
    @Binding var selection: RemoteMacID?
    /// Takes the workspace's ID and its host.
    let onOpen: (String, RemoteMacID) -> Void
    /// Takes the group's ID and its host.
    let onOpenGroup: (String, RemoteMacID) -> Void
    let onConnect: () -> Void
    let onDisconnect: () -> Void
    let onEditAddress: () -> Void
    let onRemove: () -> Void
    let onPair: () -> Void
    let onDismissNotice: (UUID) -> Void

    @FocusState private var isListFocused: Bool

    /// What one line of the list shows. Only hosts can be selected.
    private enum Line: Identifiable {
        case host(RemoteMacConnectRow)
        case group(RemoteMacWorkspaceGroup, workspaceCount: String, host: RemoteMacID)
        case workspace(RemoteMacConnectRow.WorkspaceLine, isInGroup: Bool, host: RemoteMacID)
        case noWorkspaces(host: RemoteMacID)

        enum ID: Hashable {
            case host(RemoteMacID)
            case group(String, host: RemoteMacID)
            case workspace(String, host: RemoteMacID)
            case noWorkspaces(host: RemoteMacID)
        }

        var id: ID {
            switch self {
            case .host(let row): .host(row.id)
            case .group(let group, _, let host): .group(group.id, host: host)
            case .workspace(let workspace, _, let host): .workspace(workspace.id, host: host)
            case .noWorkspaces(let host): .noWorkspaces(host: host)
            }
        }

        var isHost: Bool { if case .host = self { true } else { false } }
    }

    /// These don't depend on the selection. Otherwise the first click of a double-click could move the
    /// rows, and the second one would connect to another host.
    private var lines: [Line] {
        rows.flatMap { row -> [Line] in
            guard row.state == .connected else { return [.host(row)] }
            guard !row.sections.isEmpty else { return [.host(row), .noWorkspaces(host: row.id)] }
            return [.host(row)] + row.sections.flatMap { section -> [Line] in
                let heading = section.group.map {
                    [Line.group($0, workspaceCount: section.workspaceCount, host: row.id)]
                } ?? []
                return heading + section.workspaces.map {
                    .workspace($0, isInGroup: section.group != nil, host: row.id)
                }
            }
        }
    }

    private var actions: Set<RemoteMacConnectRow.Action> {
        rows.first { $0.id == selection }?.actions ?? []
    }

    var body: some View {
        VStack(spacing: 0) {
            if let pairingsProblem, !rows.isEmpty {
                RemoteMacConnectWarning(text: pairingsProblem).padding(12)
                Divider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ForEach(notices) { notice in
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    RemoteMacConnectWarning(text: notice.text)
                    Button(String(localized: "common.ok", defaultValue: "OK")) { onDismissNotice(notice.id) }
                        .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            Divider()
            buttons
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
        }
        .frame(minWidth: 700, minHeight: 300)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button(
                String(localized: "remoteMac.connect.pairAnother", defaultValue: "Pair with Another Mac…"),
                action: onPair
            )
            Spacer(minLength: 16)
            Button(String(localized: "remoteMac.connect.remove", defaultValue: "Remove…"), action: onRemove)
                .disabled(!actions.contains(.remove))
            Button(
                String(localized: "remoteMac.connect.editAddress", defaultValue: "Edit Address…"),
                action: onEditAddress
            )
            .disabled(!actions.contains(.editAddress))
            if actions.contains(.disconnect) {
                Button(
                    String(localized: "remoteMac.connect.disconnect", defaultValue: "Disconnect"), action: onDisconnect
                )
            } else {
                Button(String(localized: "remoteMac.connect.connect", defaultValue: "Connect"), action: onConnect)
                    // Return connects. It must never disconnect.
                    .keyboardShortcut(.defaultAction)
                    .disabled(!actions.contains(.connect))
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        // A list that is there before its window is key doesn't get the focus.
        if hasLoaded, !rows.isEmpty {
            List(selection: selectedLine) {
                ForEach(lines) { line in
                    Group {
                        switch line {
                        case .host(let row):
                            RemoteMacConnectRowView(row: row)
                        case .group(let group, let workspaceCount, let host):
                            RemoteMacConnectGroupView(
                                name: group.name, workspaceCount: workspaceCount, canOpen: !isOpening,
                                progress: progress(of: group.id, on: host)
                            ) {
                                onOpenGroup(group.id, host)
                            }
                            .equatable()
                        case .workspace(let workspace, let isInGroup, let host):
                            RemoteMacConnectWorkspaceView(
                                workspace: workspace, isInGroup: isInGroup, canOpen: !isOpening
                            ) {
                                onOpen(workspace.id, host)
                            }
                            .equatable()
                        case .noWorkspaces:
                            Text(String(
                                localized: "remoteMac.connect.noWorkspaces", defaultValue: "No open workspaces"
                            ))
                            .foregroundStyle(.secondary)
                            .padding(.leading, RemoteMacConnectWorkspaceView.indent)
                        }
                    }
                    .selectionDisabled(!line.isHost)
                }
            }
            .contextMenu(forSelectionType: Line.ID.self) { _ in
            } primaryAction: { lines in
                guard lines.count == 1, case .host(let id)? = lines.first else { return }
                selection = id
                onConnect()
            }
            .focused($isListFocused)
            .onAppear { isListFocused = true }
        } else if let pairingsProblem {
            message(pairingsProblem)
        } else if hasLoaded {
            message(String(
                localized: "remoteMac.connect.empty",
                defaultValue: "No paired Macs. To add one, choose Pair with Another Mac…"
            ))
        } else {
            Color.clear
        }
    }

    private func progress(of groupID: String, on host: RemoteMacID) -> String? {
        guard let openingGroup, openingGroup.id == groupID, openingGroup.host == host else { return nil }
        return openingGroup.text
    }

    private var selectedLine: Binding<Line.ID?> {
        Binding {
            selection.map(Line.ID.host)
        } set: { line in
            guard case .host(let id)? = line else { return selection = nil }
            selection = id
        }
    }

    private func message(_ text: String) -> some View {
        Text(verbatim: text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
            .frame(maxWidth: 380)
            .padding(24)
    }
}
