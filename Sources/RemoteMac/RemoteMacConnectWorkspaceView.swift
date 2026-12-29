import SwiftUI

/// Fork: one of a connected host's workspaces in the Connect window.
struct RemoteMacConnectWorkspaceView: View {
    private typealias Row = RemoteMacConnectRowView
    /// Puts the name below the host's name, which follows its symbol.
    static let indent: CGFloat = 22

    let workspace: RemoteMacConnectRow.WorkspaceLine
    /// Whether it is below the heading of a group, and so one step further in.
    let isInGroup: Bool
    let canOpen: Bool
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: Row.columnSpacing) {
            Text(verbatim: workspace.name)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(Text(verbatim: workspace.name))
            Text(verbatim: workspace.terminals)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: Row.addressWidth, alignment: .leading)
            Button(String(localized: "remoteMac.connect.open", defaultValue: "Open"), action: onOpen)
                .controlSize(.small)
                .disabled(!canOpen)
                .accessibilityLabel(String(
                    localized: "remoteMac.connect.open.named", defaultValue: "Open \(workspace.name)"
                ))
                .frame(width: Row.stateWidth, alignment: .leading)
        }
        .padding(.leading, isInGroup ? 2 * Self.indent : Self.indent)
        .padding(.vertical, 2)
    }
}
