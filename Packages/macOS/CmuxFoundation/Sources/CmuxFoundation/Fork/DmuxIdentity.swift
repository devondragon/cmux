import Foundation

/// Identity of dmux, a personal fork build of cmux that runs beside the
/// official cmux app.
///
/// cmux derives its socket, update channel and config fallbacks from the
/// bundle identifier, and only recognizes its own channel names
/// (`com.cmuxterm.app.{debug,nightly,rc,staging}`). Any other identifier is
/// treated as the official release, which would make dmux share the official
/// app's control socket and update feed. dmux is therefore classified as an
/// isolated, locally built channel, the same way cmux treats staging builds.
public enum DmuxIdentity {
    /// The app's name.
    public static let appName = "dmux"

    /// The dmux app's bundle identifier.
    public static let bundleIdentifier = "com.devondragon.dmux"

    /// The Apple developer team that signs dmux.
    ///
    /// All Swift code uses this constant. Scripts ask
    /// `scripts/dmux/signing-identity.sh --team`, and
    /// `tests/test_dmux_apply_identity.py` checks that both are the same.
    public static let teamIdentifier = "65282Z2WSL"

    /// The bundle identifier of the Computer Use helper inside dmux. It differs
    /// from the one in cmux, because macOS keeps one set of privacy permissions
    /// per identifier. `scripts/dmux/apply-identity.py` writes it into the helper.
    public static let computerUseHelperBundleIdentifier = "com.devondragon.dmux.cua"

    /// The slug that scopes dmux's socket and marker file names.
    public static let channelSlug = "dmux"

    /// Where `cmux ssh` installs cmux-tui on a server. cmux has its own copy there,
    /// often of another version, and each app replaces the one that it finds.
    public static let serverProgram = "~/.local/bin/dmux-tui"

    /// The cmux-tui session of dmux on a server. Its daemon, sockets and saved state
    /// are named after it.
    public static let serverSession = "dmux"

    /// Whether `bundleIdentifier` is the dmux app.
    public static func matches(_ bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines) == Self.bundleIdentifier
    }

    /// Whether the running app is dmux. A command-line tool inside the app isn't:
    /// it has to look up the bundle around it.
    public static var isRunningApp: Bool { matches(Bundle.main.bundleIdentifier) }

    /// The one team whose signature the app `bundleIdentifier` accepts on its
    /// own helpers: the fork's for dmux, and `upstream` for every other app.
    public static func signingTeam(ofApp bundleIdentifier: String?, upstream: String) -> String {
        matches(bundleIdentifier) ? teamIdentifier : upstream
    }
}
