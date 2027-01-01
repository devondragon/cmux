import Accessibility
import AppKit
import CmuxFoundation
import SwiftUI

/// **Remote Macs** section under Remote & Devices: which Macs can use this one, and which ones it
/// can use.
///
/// This needs no account. ``ComputersSection`` is the account-based feature.
struct RemoteMacsSection: View {
    private let actions: RemoteMacsSettingsActions
    @State private var pairing: RemoteMacsPairingModel
    @State private var snapshot = RemoteMacsSettingsSnapshot()
    @State private var showsPairSheet = false
    /// The port as typed, or nil while the field follows the snapshot.
    @State private var editedPort: String?

    init(actions: RemoteMacsSettingsActions) {
        self.actions = actions
        _pairing = State(initialValue: RemoteMacsPairingModel(
            actions: actions,
            copy: { RemoteMacsCodePasteboard(pasteboard: .general).copy($0) },
            announce: { text in
                // The sheet's content changes at the same time, and that must not cut the text off.
                var announcement = AttributedString(text)
                announcement.accessibilitySpeechAnnouncementPriority = .high
                AccessibilityNotification.Announcement(announcement).post()
            }
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsSectionHeader(SettingsSectionID.remoteMacs.title, section: .remoteMacs)
            accessCard
            SettingsSectionHeader(String(
                localized: "settings.remoteMacs.laptops",
                defaultValue: "Macs that can connect to this one",
                bundle: .module
            ))
            laptopsCard
            SettingsSectionHeader(String(
                localized: "settings.remoteMacs.hosts",
                defaultValue: "Macs this one can connect to",
                bundle: .module
            ))
            hostsCard
        }
        .task {
            for await value in actions.updates() {
                guard !Task.isCancelled else { break }
                snapshot = value
            }
        }
        .onChange(of: snapshot.port) { editedPort = nil }
        .onChange(of: access.isOn) { _, isOn in
            // The host has ended the code by now.
            if !isOn { showsPairSheet = false }
        }
        .sheet(isPresented: $showsPairSheet) {
            RemoteMacsPairSheet(model: pairing, addresses: snapshot.addresses, blockingMessage: snapshot.blockingMessage)
        }
    }

    private var access: RemoteMacsAccessControl { RemoteMacsAccessControl(snapshot) }

    // MARK: Access

    private var accessCard: some View {
        SettingsCard {
            SettingsCardRow(
                configurationReview: .settingsOnly,
                searchAnchorID: "setting:remoteMacs:allow-connections",
                access.title,
                subtitle: access.help
            ) {
                Toggle(access.title, isOn: Binding(
                    get: { access.isOn },
                    set: { isOn in Task { await actions.setAllowed(isOn) } }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!access.isEnabled)
                .accessibilityIdentifier("SettingsRemoteMacsAllowToggle")
            }
            // Whatever the setting is, or the lists would look empty.
            if let message = snapshot.pairingsMessage { RemoteMacsWarning(text: message).padding(.bottom, 9) }
            if access.isOn {
                if let message = snapshot.keyMessage { RemoteMacsWarning(text: message).padding(.bottom, 9) }
                if let message = snapshot.listenerMessage { RemoteMacsWarning(text: message).padding(.bottom, 9) }
                if !snapshot.addresses.isEmpty {
                    SettingsCardDivider()
                    addressRow
                }
            }
            SettingsCardDivider()
            keepAwakeRow
            SettingsCardDivider()
            portRow
        }
    }

    private var addressRow: some View {
        SettingsCardRow(
            configurationReview: .settingsOnly,
            String(localized: "settings.remoteMacs.address", defaultValue: "Address", bundle: .module),
            // VoiceOver reads from top to bottom, and the title has to come before the addresses.
            verticalAlignment: .firstTextBaseline
        ) {
            RemoteMacsAddressList(addresses: snapshot.addresses)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("SettingsRemoteMacsAddress")
        }
    }

    private var keepAwakeRow: some View {
        SettingsCardRow(
            configurationReview: .settingsOnly,
            searchAnchorID: "setting:remoteMacs:keep-awake",
            access.keepAwakeTitle,
            subtitle: access.keepAwakeHelp
        ) {
            Toggle(access.keepAwakeTitle, isOn: Binding(
                get: { snapshot.keepsAwake }, set: { actions.setKeepsAwake($0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityIdentifier("SettingsRemoteMacsKeepAwakeToggle")
        }
        .disabled(!access.isOn)
    }

    private var portField: RemoteMacsPortField {
        RemoteMacsPortField(text: editedPort ?? String(snapshot.port))
    }

    private var portRow: some View {
        SettingsCardRow(
            configurationReview: .settingsOnly,
            searchAnchorID: "setting:remoteMacs:port",
            String(localized: "settings.remoteMacs.port", defaultValue: "Port for paired Macs", bundle: .module),
            subtitle: portField.message
        ) {
            HStack(spacing: 8) {
                TextField(
                    String(localized: "settings.remoteMacs.port", defaultValue: "Port for paired Macs", bundle: .module),
                    text: Binding(get: { portField.text }, set: { editedPort = $0 })
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 76)
                .onSubmit { applyPort() }
                .accessibilityIdentifier("SettingsRemoteMacsPortField")
                Button(String(localized: "settings.remoteMacs.port.apply", defaultValue: "Apply", bundle: .module)) { applyPort() }
                    .controlSize(.small)
                    .disabled(!portField.canApply(over: snapshot.port))
                    .accessibilityIdentifier("SettingsRemoteMacsPortApply")
            }
        }
        .disabled(!access.isEnabled)
    }

    private func applyPort() {
        guard portField.canApply(over: snapshot.port), let port = portField.port else { return }
        Task { await actions.setPort(port) }
    }

    // MARK: Paired Macs

    private var laptopsCard: some View {
        SettingsCard {
            if snapshot.laptops.isEmpty, !snapshot.pairingsAreUnreadable {
                SettingsCardNote(String(localized: "settings.remoteMacs.laptops.none", defaultValue: "None.", bundle: .module))
                SettingsCardDivider()
            }
            ForEach(snapshot.laptops) { laptop in
                RemoteMacsSettingsRow(
                    name: laptop.name,
                    pairedAt: laptop.pairedAt,
                    symbolName: "laptopcomputer",
                    isConnected: laptop.isConnected,
                    removalHelp: String(
                        localized: "settings.remoteMacs.laptop.remove.help",
                        defaultValue: "This ends its connection. It can't connect again until you pair it again.",
                        bundle: .module
                    ),
                    identifier: "SettingsRemoteMacsRemoveLaptop.\(laptop.id)",
                    remove: { await actions.removeLaptop(laptop.id) }
                )
                SettingsCardDivider()
            }
            RemoteMacsRemovalMessages(notices: snapshot.laptopNotices, dismiss: actions.dismissNotice)
            HStack {
                Button(String(localized: "settings.remoteMacs.pair", defaultValue: "Pair a Mac…", bundle: .module)) {
                    showsPairSheet = true
                }
                .disabled(!access.canPair)
                .accessibilityIdentifier("SettingsRemoteMacsPair")
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .settingsSearchAnchors(["setting:remoteMacs:pair"])
        }
    }

    private var hostsCard: some View {
        SettingsCard {
            if snapshot.hosts.isEmpty, !snapshot.pairingsAreUnreadable {
                SettingsCardNote(String(
                    localized: "settings.remoteMacs.hosts.none",
                    defaultValue: "None. Choose File > Connect to Remote dmux Host…",
                    bundle: .module
                ))
                SettingsCardDivider()
            }
            ForEach(snapshot.hosts) { host in
                RemoteMacsSettingsRow(
                    name: host.name,
                    pairedAt: host.pairedAt,
                    symbolName: "desktopcomputer",
                    isConnected: host.isConnected,
                    isRemoving: host.isRemoving,
                    removalHelp: String(
                        localized: "settings.remoteMacs.host.remove.help",
                        defaultValue: "Its workspaces close on this Mac and stay open on the other one. To connect again, you have to pair again.",
                        bundle: .module
                    ),
                    identifier: "SettingsRemoteMacsRemoveHost.\(host.id)",
                    remove: { await actions.removeHost(host.id) }
                )
                SettingsCardDivider()
            }
            RemoteMacsRemovalMessages(notices: snapshot.hostNotices, dismiss: actions.dismissNotice)
            HStack {
                Button(String(
                    localized: "settings.remoteMacs.connect",
                    defaultValue: "Connect to Remote dmux Host…",
                    bundle: .module
                )) {
                    actions.showConnectWindow()
                }
                .accessibilityIdentifier("SettingsRemoteMacsConnect")
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
    }
}
