import SwiftUI

/// Fork: one paired host in the Connect window.
struct RemoteMacConnectRowView: View {
    static let columnSpacing: CGFloat = 12
    static let addressWidth: CGFloat = 220
    static let stateWidth: CGFloat = 130

    let row: RemoteMacConnectRow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Self.columnSpacing) {
                Label {
                    Text(verbatim: row.name).lineLimit(1).truncationMode(.tail)
                } icon: {
                    Image(systemName: "desktopcomputer")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(Text(verbatim: row.name))
                Text(verbatim: row.address)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: Self.addressWidth, alignment: .leading)
                    .help(Text(verbatim: row.address))
                Text(verbatim: stateText)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: Self.stateWidth, alignment: .leading)
            }
            if let problem = row.problem {
                // It comes back after every automatic attempt.
                RemoteMacConnectWarning(text: problem, isAnnounced: false)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    var stateText: String {
        switch row.state {
        case .notConnected, .failed:
            String(localized: "remoteMac.connect.state.notConnected", defaultValue: "Not connected")
        case .connecting:
            String(localized: "remoteMac.connect.state.connecting", defaultValue: "Connecting…")
        case .connected:
            String(localized: "remoteMac.connect.state.connected", defaultValue: "Connected")
        case .retrying:
            String(localized: "remoteMac.connect.state.retrying", defaultValue: "Trying again…")
        case .removing:
            String(localized: "remoteMac.connect.state.removing", defaultValue: "Removing…")
        }
    }
}
