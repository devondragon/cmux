import CmuxFoundation
import SwiftUI

/// Shows a pairing code to type on the other Mac.
struct RemoteMacsPairSheet: View {
    let model: RemoteMacsPairingModel
    /// Where the other Mac reaches this one.
    let address: String
    /// Why no Mac can connect, or nil.
    let blockingMessage: String?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "settings.remoteMacs.pair.title", defaultValue: "Pair a Mac", bundle: .module))
                .cmuxFont(size: 15, weight: .semibold)
                .accessibilityAddTraits(.isHeader)
            content
            HStack {
                Spacer()
                buttons
            }
        }
        .padding(20)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        // Agents can capture windows over the socket.
        .modifier(WindowCaptureProtection())
        .onAppear {
            model.open()
            // It can come between the click and the sheet.
            if let blockingMessage { model.block(blockingMessage) }
        }
        .onChange(of: blockingMessage) {
            if let blockingMessage { model.block(blockingMessage) }
        }
        .onDisappear { model.close() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .closed, .starting:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 120)
                .accessibilityLabel(String(localized: "settings.remoteMacs.pair.starting", defaultValue: "Making a code", bundle: .module))
        case .code(let code):
            instructions
            codeCard(code)
        case .expired:
            message(symbolName: "clock.badge.xmark", color: .secondary)
        case .paired:
            message(symbolName: "checkmark.circle.fill", color: .green)
        case .unavailable:
            message(symbolName: "exclamationmark.triangle.fill", color: .orange)
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(
                localized: "settings.remoteMacs.pair.instructions",
                defaultValue: "On the other Mac, choose File > Connect to Remote dmux Host… and enter this address and code.",
                bundle: .module
            ))
            Text(String(
                localized: "settings.remoteMacs.pair.warning",
                defaultValue: "You and any agents on that Mac will be able to run commands on this one.",
                bundle: .module
            ))
        }
        .cmuxFont(size: 13)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func codeCard(_ code: RemoteMacsPairingCode) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(address)
                    .cmuxFont(size: 13)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("RemoteMacsPairAddress")
                HStack(spacing: 12) {
                    // Not selectable. Copying a selection would leave out the concealed marker.
                    Text(code.text)
                        .cmuxFont(size: 20, weight: .semibold, design: .monospaced)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .accessibilityLabel(code.spoken)
                        .accessibilityIdentifier("RemoteMacsPairCode")
                    Spacer(minLength: 0)
                    Button(String(localized: "settings.remoteMacs.pair.copy", defaultValue: "Copy", bundle: .module)) {
                        model.copyCode()
                    }
                    .accessibilityLabel(String(localized: "settings.remoteMacs.pair.copy.label", defaultValue: "Copy Code", bundle: .module))
                    .accessibilityIdentifier("RemoteMacsPairCopy")
                }
                Text(String(localized: "settings.remoteMacs.pair.timeLeft", defaultValue: "\(model.timeLeft) left", bundle: .module))
                    .cmuxFont(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("RemoteMacsPairTimeLeft")
            }
            .padding(14)
        }
    }

    private func message(symbolName: String, color: Color) -> some View {
        Label {
            Text(model.message ?? "").fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbolName).foregroundStyle(color)
        }
        .cmuxFont(size: 13)
        .padding(.vertical, 6)
        .accessibilityIdentifier("RemoteMacsPairMessage")
    }

    @ViewBuilder
    private var buttons: some View {
        switch model.phase {
        case .closed, .starting, .code:
            cancelButton
        case .expired:
            cancelButton
            Button(String(localized: "settings.remoteMacs.pair.newCode", defaultValue: "New Code", bundle: .module)) {
                model.requestNewCode()
            }
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("RemoteMacsPairNewCode")
        case .paired, .unavailable:
            Button(String(localized: "settings.remoteMacs.pair.done", defaultValue: "Done", bundle: .module)) { dismiss() }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("RemoteMacsPairDone")
                .background {
                    // A button takes one shortcut, and Escape has to work here too.
                    Button("") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
        }
    }

    private var cancelButton: some View {
        Button(String(localized: "settings.remoteMacs.cancel", defaultValue: "Cancel", bundle: .module)) { dismiss() }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("RemoteMacsPairCancel")
    }
}
