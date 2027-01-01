import Foundation

/// Fork: whether paired Macs may connect to this one, on which port, and whether it stays awake for them.
///
/// These settings are not in `SettingCatalog` on purpose. The CLI, the automation socket and
/// `cmux.json` can change what is listed there, and agents and projects can use all three.
/// Only the app's own windows change these.
struct RemoteMacPreferences: Sendable {
    /// Below the range from which macOS hands out ports.
    static let defaultPort: UInt16 = 47611

    private static let allowsConnectionsKey = "remoteMac.allowsConnections"
    private static let portKey = "remoteMac.port"
    private static let keepsAwakeKey = "remoteMac.keepsAwake"

    // UserDefaults is documented as thread-safe but isn't marked Sendable. The reference never changes.
    nonisolated(unsafe) private let defaults: UserDefaults

    private let domain: String?

    /// - Parameter domain: The name under which `defaults` saves its values. For the standard
    ///   defaults that is the app's bundle ID.
    init(defaults: UserDefaults, domain: String? = Bundle.main.bundleIdentifier) {
        self.defaults = defaults
        self.domain = domain
    }

    /// Off by default. The listener reads it from its own actor at every step of a handshake.
    var allowsConnections: Bool {
        get { saved(Self.allowsConnectionsKey) as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: Self.allowsConnectionsKey) }
    }

    /// The TCP port to listen on. A saved value that isn't a port counts as the default.
    var port: UInt16 {
        get {
            guard let saved = saved(Self.portKey) as? Int,
                  let port = UInt16(exactly: saved), port > 0 else { return Self.defaultPort }
            return port
        }
        nonmutating set { defaults.set(Int(newValue), forKey: Self.portKey) }
    }

    /// Whether this Mac stays awake while it listens and is on power. Off by default.
    var keepsAwake: Bool {
        get { saved(Self.keepsAwakeKey) as? Bool ?? false }
        nonmutating set { defaults.set(newValue, forKey: Self.keepsAwakeKey) }
    }

    /// The value that the app saved.
    ///
    /// `-remoteMac.allowsConnections '<true/>'` on the command line would otherwise outrank it, so
    /// the switch couldn't turn it off.
    private func saved(_ key: String) -> Any? {
        guard defaults.volatileDomain(forName: UserDefaults.argumentDomain)[key] != nil else {
            return defaults.object(forKey: key)
        }
        return domain.flatMap { defaults.persistentDomain(forName: $0) }?[key]
    }
}
