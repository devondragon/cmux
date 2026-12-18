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
    /// The dmux app's bundle identifier.
    public static let bundleIdentifier = "com.devondragon.dmux"

    /// The slug that scopes dmux's socket and marker file names.
    public static let channelSlug = "dmux"

    /// Whether `bundleIdentifier` is the dmux app.
    public static func matches(_ bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines) == Self.bundleIdentifier
    }
}
