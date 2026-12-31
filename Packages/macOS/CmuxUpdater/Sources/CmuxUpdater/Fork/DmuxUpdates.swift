import Foundation

/// Where dmux, the fork build of cmux, gets its updates.
///
/// `scripts/dmux/release.sh` writes ``feedURL`` into a release's `Info.plist`.
/// A local build from `scripts/dmux/build-and-install.sh` doesn't have it, and
/// stays off every update feed.
enum DmuxUpdates {
    /// `DmuxIdentity.bundleIdentifier` in CmuxFoundation, which this package doesn't import.
    static let bundleIdentifier = "com.devondragon.dmux"
    /// The appcast of the latest published release.
    static let feedURL = "https://github.com/devondragon/cmux/releases/latest/download/appcast.xml"
    /// The disk image of the latest published release.
    static let downloadURL = "https://github.com/devondragon/cmux/releases/latest/download/dmux-macos-arm64.dmg"
    /// Set while the last dmux that ran was a release.
    static let releaseMarkerKey = "dmux.updates.release"
    /// How often a release looks for updates: once a day.
    static let checkInterval: TimeInterval = 60 * 60 * 24

    /// Whether the running app is dmux.
    static var isRunningApp: Bool { Bundle.main.bundleIdentifier == bundleIdentifier }

    /// Whether an app with these `Info.plist` values is a published dmux release.
    static func isRelease(bundleIdentifier: String?, feedURL: String?) -> Bool {
        bundleIdentifier == Self.bundleIdentifier && feedURL == Self.feedURL
    }

    /// Turns the daily check on when a release follows a local build.
    ///
    /// A local build saves "automatic checks off" in the settings that both
    /// share. Later releases leave the setting alone, so a user can turn it off.
    static func prepare(_ defaults: UserDefaults, isRelease: Bool) {
        guard isRelease else {
            defaults.removeObject(forKey: releaseMarkerKey)
            return
        }
        guard !defaults.bool(forKey: releaseMarkerKey) else { return }
        defaults.set(true, forKey: UpdateSettings.automaticChecksKey)
        defaults.set(checkInterval, forKey: UpdateSettings.scheduledCheckIntervalKey)
        defaults.set(true, forKey: releaseMarkerKey)
    }

    /// The page of a release, which has its notes.
    static func releaseNotesURL(version: String) -> URL? {
        URL(string: "https://github.com/devondragon/cmux/releases/tag/dmux-v\(version)")
    }
}
