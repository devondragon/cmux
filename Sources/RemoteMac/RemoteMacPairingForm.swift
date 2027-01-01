import CmuxFoundation
import CmuxRemoteMac
import SwiftUI

/// Fork: asks which host to pair with and for the code that it shows.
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
                localized: "remoteMac.pairing.steps",
                defaultValue: "On the other Mac, open Settings > Remote Macs in dmux and choose Pair a Mac… Then choose that Mac here and enter the code it shows."
            ))
            .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                if draft.isSearching || !draft.findings.hosts.isEmpty {
                    GridRow {
                        Text(macLabel)
                        macs
                    }
                }
                if draft.selectedHost == nil {
                    GridRow {
                        Text(addressLabel)
                        TextField(addressLabel, text: $draft.address, prompt: Text(verbatim: "studio.local"))
                            .focused($focus, equals: .address)
                            .accessibilityIdentifier("RemoteMacPairingAddress")
                    }
                }
                GridRow {
                    Text(codeLabel).gridColumnAlignment(.trailing)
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
            if draft.findings.isLocalNetworkDenied {
                Text(String(
                    localized: "remoteMac.pairing.localNetworkDenied",
                    defaultValue: "dmux can't look for Macs on your local network. To allow it, turn on dmux in System Settings > Privacy & Security > Local Network."
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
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
        // The address field comes and goes with the choice. Whoever is typing a code stays there.
        .onChange(of: draft.selectedHost == nil) { _, needsAddress in
            focus = needsAddress ? .address : .code
        }
        // The code is gone after a failed attempt, so that is where to go on.
        .onChange(of: draft.isPairing) { _, isPairing in
            if !isPairing { focus = .code }
        }
    }

    @ViewBuilder private var macs: some View {
        if draft.findings.hosts.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(String(
                    localized: "remoteMac.pairing.searching",
                    defaultValue: "Looking for your Macs…"
                ))
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        } else {
            Picker(macLabel, selection: selection) {
                ForEach(draft.findings.hosts) { host in
                    (Text(verbatim: host.name) + Text(verbatim: "  \(detail(of: host))").foregroundStyle(.secondary))
                        .tag(RemoteMacPairingDraft.Choice.found(host.id))
                }
                Text(String(localized: "remoteMac.pairing.otherAddress", defaultValue: "Other address"))
                    .tag(RemoteMacPairingDraft.Choice.address)
            }
            .pickerStyle(.radioGroup)
            .accessibilityIdentifier("RemoteMacPairingMac")
        }
    }

    private var selection: Binding<RemoteMacPairingDraft.Choice> {
        Binding { draft.selectedHost.map { .found($0.id) } ?? .address } set: { draft.choice = $0 }
    }

    /// Where a Mac was found. The address is there only to tell two Macs with one name apart.
    private func detail(of host: RemoteMacFoundHost) -> String {
        let source = switch host.source {
        case .localNetwork: String(localized: "remoteMac.pairing.source.localNetwork", defaultValue: "Local network")
        case .tailscale: String(localized: "remoteMac.pairing.source.tailscale", defaultValue: "Tailscale")
        }
        let isOnlyOne = draft.findings.hosts.count { $0.name == host.name } == 1
        return isOnlyOne ? source : "\(source), \(host.address.display)"
    }

    private var macLabel: String {
        String(localized: "remoteMac.pairing.mac", defaultValue: "Mac")
    }

    private var addressLabel: String {
        String(localized: "remoteMac.form.address", defaultValue: "Address")
    }

    private var codeLabel: String {
        String(localized: "remoteMac.pairing.code", defaultValue: "Code")
    }
}
