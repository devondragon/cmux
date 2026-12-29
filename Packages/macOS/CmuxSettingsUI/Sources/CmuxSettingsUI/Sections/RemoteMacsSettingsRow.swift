import CmuxFoundation
import SwiftUI

/// A paired Mac with its Remove button. Asks for confirmation before it removes the Mac.
struct RemoteMacsSettingsRow: View {
    let name: String
    let pairedAt: Date
    let symbolName: String
    let isConnected: Bool
    /// Whether the app is removing it, no matter who asked for that.
    var isRemoving = false
    /// What removing this Mac does.
    let removalHelp: String
    let identifier: String
    let remove: () async -> Void

    @State private var confirmsRemoval = false
    @State private var isWaiting = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbolName)
                .font(.system(size: 17, weight: .light))
                .foregroundStyle(.secondary)
                // Symbols differ in height, and the rows must not.
                .frame(width: 26, height: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    Text(name)
                        .cmuxFont(size: 13, weight: .medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(name)
                    if isRemoving || isWaiting { removingLabel } else if isConnected { connectedLabel }
                }
                Text(pairedText)
                    .cmuxFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(String(localized: "settings.remoteMacs.remove", defaultValue: "Remove…", bundle: .module)) {
                confirmsRemoval = true
            }
            .controlSize(.small)
            .disabled(isRemoving || isWaiting)
            .accessibilityLabel(String(localized: "settings.remoteMacs.remove.named", defaultValue: "Remove \(name)", bundle: .module))
            .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .confirmationDialog(
            String(localized: "settings.remoteMacs.remove.confirm", defaultValue: "Remove \(name)?", bundle: .module),
            isPresented: $confirmsRemoval
        ) {
            Button(String(localized: "settings.remoteMacs.remove.action", defaultValue: "Remove", bundle: .module), role: .destructive) {
                isWaiting = true
                Task {
                    await remove()
                    isWaiting = false
                }
            }
            Button(String(localized: "settings.remoteMacs.cancel", defaultValue: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text(verbatim: "\(pairedText)\n\n\(removalHelp)")
        }
    }

    private var removingLabel: some View {
        Text(String(localized: "settings.remoteMacs.removing", defaultValue: "Removing…", bundle: .module))
            .cmuxFont(.caption)
            .foregroundStyle(.secondary)
            .fixedSize()
    }

    private var connectedLabel: some View {
        HStack(spacing: 5) {
            Circle().fill(.green).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(String(localized: "settings.remoteMacs.connected", defaultValue: "Connected now", bundle: .module))
                .cmuxFont(.caption)
                .foregroundStyle(.secondary)
        }
        .fixedSize()
    }

    private var pairedText: String { RemoteMacsPairingDate(pairedAt).text() }
}
