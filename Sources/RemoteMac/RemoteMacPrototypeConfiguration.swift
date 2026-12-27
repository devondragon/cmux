#if DEBUG
import CMUXMobileCore
import CmuxSurfaceCatalogModel
import Darwin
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
        case unreadable(Int32)
        case unwritable(Int32)
        case notPrivate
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

    /// Checks and reads through one descriptor, so the file that was checked is
    /// the file that is read, and a symlink can't stand in for it.
    static func load(from url: URL) throws -> Self {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw LoadError.unreadable(errno) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw LoadError.unreadable(errno) }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw LoadError.notPrivate
        }
        let configuration = try JSONDecoder().decode(Self.self, from: try handle.readToEnd() ?? Data())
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

    /// Writes a new owner-only file and moves it into place, so the key is
    /// never readable by others, even for a moment.
    func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw LoadError.unwritable(errno) }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.close()
            guard rename(temporary.path, url.path) == 0 else { throw LoadError.unwritable(errno) }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }
}
#endif
