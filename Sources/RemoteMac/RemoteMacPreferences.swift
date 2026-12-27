import Foundation

/// Fork: whether paired Macs may connect to this one, and on which port.
///
/// These settings are not in `SettingCatalog` on purpose. The CLI, the automation socket and
/// `cmux.json` can change what is listed there, and agents and projects can use all three.
/// Only the app's own windows change these.
struct RemoteMacPreferences: Sendable {
    /// Below the range from which macOS hands out ports.
    static let defaultPort: UInt16 = 47611

    private static let allowsConnectionsKey = "remoteMac.allowsConnections"
    private static let portKey = "remoteMac.port"

    // UserDefaults is documented as thread-safe but isn't marked Sendable. The reference never changes.
    nonisolated(unsafe) private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Off by default. The listener reads it from its own actor at every step of a handshake.
    var allowsConnections: Bool {
        // `bool(forKey:)` would also take text, which is what a launch argument is.
        get { defaults.object(forKey: Self.allowsConnectionsKey) as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: Self.allowsConnectionsKey) }
    }

    /// The TCP port to listen on. A saved value that isn't a port counts as the default.
    var port: UInt16 {
        get {
            guard let saved = defaults.object(forKey: Self.portKey) as? Int,
                  let port = UInt16(exactly: saved), port > 0 else { return Self.defaultPort }
            return port
        }
        nonmutating set { defaults.set(Int(newValue), forKey: Self.portKey) }
    }
}
