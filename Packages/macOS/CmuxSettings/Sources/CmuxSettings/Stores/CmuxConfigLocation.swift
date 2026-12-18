import CmuxFoundation
import Foundation

/// Conventional on-disk locations for the cmux JSON config.
///
/// A small value-typed bundle of URLs. Construct one with an explicit `home`
/// directory and inject it into the parts of the app that need to know where
/// the config file lives. No shared singletons; tests use a custom `home` URL
/// pointing into a temp directory.
///
/// ```swift
/// let locations = CmuxConfigLocation()
/// let store = JSONConfigStore(fileURL: locations.userConfigFile)
/// ```
public struct CmuxConfigLocation: Sendable, Hashable {
    /// The primary cmux config file: `<home>/.config/cmux/cmux.json`
    /// (`<home>/.config/dmux/cmux.json` for the dmux fork).
    public let userConfigFile: URL

    /// The legacy fallback: `<home>/.config/cmux/settings.json`. The app's
    /// settings reader checks this when the primary file is absent.
    public let legacyFallbackFile: URL

    /// Creates a location bundle anchored at the given home directory.
    ///
    /// - Parameters:
    ///   - home: The home directory to anchor paths to. Defaults to
    ///     `FileManager.default.homeDirectoryForCurrentUser`. Pass a temp URL
    ///     in tests.
    ///   - bundleIdentifier: The app the config belongs to. The dmux fork keeps
    ///     its own config directory so it never shares settings with the
    ///     official cmux app. Defaults to the running app's identifier.
    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        // `URL.appending(path:)` is the modern Foundation API (macOS 13+);
        // returns a non-optional URL without the legacy `isDirectory` flag.
        let directory = Self.configDirectoryRelativePath(bundleIdentifier: bundleIdentifier)
        self.userConfigFile = home.appending(path: "\(directory)/cmux.json")
        self.legacyFallbackFile = home.appending(path: "\(directory)/settings.json")
    }

    /// The config directory relative to the home directory: `.config/dmux`
    /// for the dmux fork, `.config/cmux` for every cmux build.
    public static func configDirectoryRelativePath(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> String {
        DmuxIdentity.matches(bundleIdentifier) ? ".config/dmux" : ".config/cmux"
    }
}
