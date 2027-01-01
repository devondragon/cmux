import Foundation

/// The state of the switch that lets paired Macs connect, after applying policy.
struct RemoteMacsAccessControl {
    /// Whether paired Macs may connect now.
    let isOn: Bool
    /// Whether the user may change the setting.
    let isEnabled: Bool
    /// Whether a new Mac can pair. A code can't work while something else keeps every Mac out.
    let canPair: Bool
    private let managedMessage: String?

    init(_ snapshot: RemoteMacsSettingsSnapshot) {
        managedMessage = snapshot.managedMessage
        isEnabled = snapshot.managedMessage == nil
        isOn = snapshot.isAllowed && isEnabled
        canPair = isOn && snapshot.blockingMessage == nil
    }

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

    var keepAwakeTitle: String {
        String(
            localized: "settings.remoteMacs.keepAwake",
            defaultValue: "Keep this Mac awake for remote connections",
            bundle: .module
        )
    }

    var keepAwakeHelp: String {
        String(
            localized: "settings.remoteMacs.keepAwake.help",
            defaultValue: "Works while connections are allowed and this Mac is on power. The display can still sleep. Closing the lid still puts the Mac to sleep unless an external display is connected.",
            bundle: .module
        )
    }
}
