import CmuxRemoteMac
import SwiftUI

/// Fork: the paired hosts, the selected one's workspaces, and the buttons.
///
/// It takes plain values, so it can be rendered without the app. Names come from other Macs, so
/// they are always shown verbatim.
struct RemoteMacConnectView: View {
    let rows: [RemoteMacConnectRow]
    let hasLoaded: Bool
    let pairingsProblem: String?
    let notice: String?
    let isOpening: Bool
    /// Setting it is the user's choice of a host.
    @Binding var selection: RemoteMacID?
    let onOpen: (String) -> Void
    let onConnect: () -> Void
    let onDisconnect: () -> Void
    let onEditAddress: () -> Void
    let onRemove: () -> Void
    let onPair: () -> Void
    let onDismissNotice: () -> Void

    @FocusState private var isListFocused: Bool

    /// What one line of the list shows. Only hosts can be selected.
    private enum Line: Identifiable {
        case host(RemoteMacConnectRow)
        case workspace(RemoteMacConnectRow.WorkspaceLine)
        case noWorkspaces

        enum ID: Hashable {
            case host(RemoteMacID)
            case workspace(String)
            case noWorkspaces
        }

        var id: ID {
            switch self {
            case .host(let row): .host(row.id)
            case .workspace(let workspace): .workspace(workspace.id)
            case .noWorkspaces: .noWorkspaces
            }
        }

        var isHost: Bool { if case .host = self { true } else { false } }
    }

    private var lines: [Line] {
        rows.flatMap { row -> [Line] in
            guard row.id == selection, row.state == .connected else { return [.host(row)] }
            return [.host(row)] + (row.workspaces.isEmpty ? [.noWorkspaces] : row.workspaces.map(Line.workspace))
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
            if let notice {
                Divider()
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    RemoteMacConnectWarning(text: notice)
                    Button(String(localized: "common.ok", defaultValue: "OK"), action: onDismissNotice)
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
                    .disabled(!actions.contains(.connect))
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !rows.isEmpty {
            List(selection: selectedLine) {
                ForEach(lines) { line in
                    Group {
                        switch line {
                        case .host(let row):
                            RemoteMacConnectRowView(row: row)
                        case .workspace(let workspace):
                            RemoteMacConnectWorkspaceView(workspace: workspace, canOpen: !isOpening) {
                                onOpen(workspace.id)
                            }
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
