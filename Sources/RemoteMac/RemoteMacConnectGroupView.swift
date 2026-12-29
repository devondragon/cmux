import SwiftUI

/// Fork: the heading of a workspace group in the Connect window, above the group's workspaces.
///
/// It is compared without its closure, so that the progress of one group draws no other line again.
struct RemoteMacConnectGroupView: View, Equatable {
    private typealias Row = RemoteMacConnectRowView

    let name: String
    /// For example "3 workspaces".
    let workspaceCount: String
    let canOpen: Bool
    /// How far it is, for example "2 of 5". It takes the place of the button.
    let progress: String?
    let onOpen: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name && lhs.workspaceCount == rhs.workspaceCount && lhs.canOpen == rhs.canOpen
            && lhs.progress == rhs.progress
    }

    var body: some View {
        HStack(spacing: Row.columnSpacing) {
            Text(verbatim: name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(Text(verbatim: name))
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: workspaceCount)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: Row.addressWidth, alignment: .leading)
            // The button keeps its place, so that the line keeps its height.
            Button(String(localized: "remoteMac.connect.openGroup", defaultValue: "Open Group"), action: onOpen)
                .controlSize(.small)
                .disabled(!canOpen)
                .accessibilityLabel(String(
                    localized: "remoteMac.connect.openGroup.named", defaultValue: "Open the group \(name)"
                ))
                .opacity(progress == nil ? 1 : 0)
                .accessibilityHidden(progress != nil)
                .overlay(alignment: .leading) {
                    if let progress { progressText(progress) }
                }
                .frame(width: Row.stateWidth, alignment: .leading)
        }
        .padding(.leading, RemoteMacConnectWorkspaceView.indent)
        .padding(.vertical, 2)
    }

    private func progressText(_ progress: String) -> some View {
        Text(verbatim: progress)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .fixedSize()
            .accessibilityLabel(String(
                localized: "remoteMac.connect.openGroup.progress.named", defaultValue: "Opening the group \(name)"
            ))
            .accessibilityValue(Text(verbatim: progress))
            .accessibilityAddTraits(.updatesFrequently)
    }
}
