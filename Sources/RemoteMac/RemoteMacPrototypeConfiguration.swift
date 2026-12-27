#if DEBUG
import CMUXMobileCore
import CmuxSurfaceCatalogModel
import Foundation

/// Fork: launch settings for the DMX-11 prototype that links two Macs with one fixed key.
///
/// The prototype runs only when `CMUX_REMOTE_MAC_PROTOTYPE_CONFIG` names a
/// file that only its owner can read, because the key in it lets the other Mac
/// run commands here. Pairing replaces the fixed key in the next step.
struct RemoteMacPrototypeConfiguration: Codable, Equatable, Sendable {
    enum Role: String, Codable, Sendable {
        case host
        case client
    }

    enum LoadError: Error, Equatable {
        case readableByOthers
        case invalidKey
        case invalidPort
        case addressNotAllowed(String)
        case missingHostIdentity
    }

    static let environmentKey = "CMUX_REMOTE_MAC_PROTOTYPE_CONFIG"
    static let keyByteCount = 32

    let role: Role
    /// The host's address: a Tailscale address, or loopback for two apps on one Mac.
    let host: String
    let port: Int
    let key: Data
    /// The host app this client expects to answer. The host writes these.
    var hostDeviceID: String?
    var hostTag: String?
    var hostName: String?

    /// Exact addresses only: `CmxLoopbackHost` also accepts `0.0.0.0` and `::`,
    /// and listening there would accept connections from every network.
    var isLoopback: Bool { host == "127.0.0.1" || host == "::1" }

    var hostInstance: SurfaceDeviceInstanceID? {
        guard let hostDeviceID, !hostDeviceID.isEmpty, let hostTag, !hostTag.isEmpty else { return nil }
        return SurfaceDeviceInstanceID(deviceID: hostDeviceID, tag: hostTag)
    }

    static func load(from url: URL, fileManager: FileManager = .default) throws -> Self {
        let mode = try fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        guard let mode, mode.intValue & 0o077 == 0 else { throw LoadError.readableByOthers }
        let configuration = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        try configuration.validate()
        return configuration
    }

    func validate() throws {
        guard key.count == Self.keyByteCount else { throw LoadError.invalidKey }
        guard (1 ... 65_535).contains(port) else { throw LoadError.invalidPort }
        guard isLoopback || CmxTailscalePeerAddress(host) != nil else {
            throw LoadError.addressNotAllowed(host)
        }
        guard role == .host || hostInstance != nil else { throw LoadError.missingHostIdentity }
    }

    /// The file to copy to the other Mac.
    func clientConfiguration(hostInstance: SurfaceDeviceInstanceID, hostName: String) -> Self {
        Self(
            role: .client, host: host, port: port, key: key,
            hostDeviceID: hostInstance.deviceID, hostTag: hostInstance.tag, hostName: hostName
        )
    }

    /// Creates the file with owner-only access, so the key is never readable by others.
    func write(to url: URL, fileManager: FileManager = .default) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try? fileManager.removeItem(at: url)
        guard fileManager.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
#endif
