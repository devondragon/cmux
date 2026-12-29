import SwiftUI

/// Fork: the name of a workspace group in the Connect window, above the group's workspaces.
struct RemoteMacConnectGroupView: View {
    let name: String

    var body: some View {
        Text(verbatim: name)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(Text(verbatim: name))
            .accessibilityAddTraits(.isHeader)
            .padding(.leading, RemoteMacConnectWorkspaceView.indent)
            .padding(.vertical, 2)
    }
}
