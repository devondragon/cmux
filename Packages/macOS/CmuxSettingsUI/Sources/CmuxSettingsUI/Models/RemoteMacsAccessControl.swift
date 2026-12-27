import Foundation

/// The state of the switch that lets paired Macs connect, after applying policy.
struct RemoteMacsAccessControl {
    /// Whether paired Macs may connect now.
    let isOn: Bool
    /// Whether the user may change the setting.
    let isEnabled: Bool
    private let managedMessage: String?

    init(_ snapshot: RemoteMacsSettingsSnapshot) {
        managedMessage = snapshot.managedMessage
        isEnabled = snapshot.managedMessage == nil
        isOn = snapshot.isAllowed && isEnabled
    }

    /// Whether a new Mac can pair.
    var canPair: Bool { isOn }

    var title: String {
        String(
            localized: "settings.remoteMacs.allow",
            defaultValue: "Allow connections from my other Macs",
            bundle: .module
        )
    }

    /// The text under the switch: why it is locked, or what turning it on allows.
    var help: String {
        managedMessage ?? String(
            localized: "settings.remoteMacs.allow.help",
            defaultValue: "Paired Macs can use your terminals, so they can run any command on this Mac.",
            bundle: .module
        )
    }
}
