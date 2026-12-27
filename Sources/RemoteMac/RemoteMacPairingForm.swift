import CmuxFoundation
import SwiftUI

/// Fork: asks for a host's address and the code that it shows.
struct RemoteMacPairingForm: View {
    private enum Field { case address, code }

    @Binding var draft: RemoteMacPairingDraft
    let onCancel: () -> Void
    let onPair: () -> Void

    @FocusState private var focus: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "remoteMac.pairing.title", defaultValue: "Pair with Another Mac"))
                .font(.headline)
            Text(String(
                localized: "remoteMac.pairing.instructions",
                defaultValue: "On the other Mac, open Settings > Remote Macs in dmux and choose Pair a Mac… Then enter the address and the code it shows."
            ))
            .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text(addressLabel).gridColumnAlignment(.trailing)
                    TextField(addressLabel, text: $draft.address, prompt: Text(verbatim: "studio.local"))
                        .focused($focus, equals: .address)
                        .accessibilityIdentifier("RemoteMacPairingAddress")
                }
                GridRow {
                    Text(codeLabel)
                    TextField(codeLabel, text: $draft.code, prompt: Text(verbatim: "XXXX-XXXX-XXXX-XXXX"))
                        .font(.body.monospaced())
                        .focused($focus, equals: .code)
                        .accessibilityIdentifier("RemoteMacPairingCode")
                }
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .disabled(draft.isPairing)
            if let problem = draft.problem { RemoteMacConnectWarning(text: problem) }
            HStack(spacing: 8) {
                if draft.isPairing {
                    ProgressView().controlSize(.small)
                    Text(String(localized: "remoteMac.pairing.progress", defaultValue: "Pairing…"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(String(localized: "common.cancel", defaultValue: "Cancel"), action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "remoteMac.pairing.pair", defaultValue: "Pair"), action: onPair)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.canPair)
            }
        }
        .padding(20)
        .frame(width: 440)
        // Agents can capture windows over the socket, and the code is in a field here.
        .modifier(WindowCaptureProtection())
        .onAppear { focus = .address }
        // The code is gone after a failed attempt, so that is where to go on.
        .onChange(of: draft.isPairing) { _, isPairing in
            if !isPairing { focus = .code }
        }
    }

    private var addressLabel: String {
        String(localized: "remoteMac.form.address", defaultValue: "Address")
    }

    private var codeLabel: String {
        String(localized: "remoteMac.pairing.code", defaultValue: "Code")
    }
}
