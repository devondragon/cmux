import Darwin
import Foundation
import Network

/// Looks up hosts with the system's name service, including `.local` and Tailscale names.
public struct SystemResolver: RemoteMacNaming {
    /// Makes a resolver.
    public init() {}

    /// Looks up the addresses of a host with `getaddrinfo`.
    ///
    /// Canceling the task does not stop a lookup that is already running.
    ///
    /// - Parameter host: A host name or a numeric address.
    /// - Returns: The addresses in the system's order of preference.
    /// - Throws: `URLError(.cannotFindHost)` when the host has no address, or
    ///   when it names a `%zone` that this Mac lacks for a link-local address.
    public func addresses(for host: String) async throws -> [NWEndpoint.Host] {
        // `getaddrinfo` blocks its thread, for many seconds when a name server
        // does not answer. Swift's concurrency pool has one thread per core and
        // does not replace a blocked one, so the call runs on a Dispatch global
        // queue, which adds threads. This also keeps it off the main actor.
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try Self.lookUp(host) })
            }
        }
    }

    /// Looks up the name of an address with `getnameinfo`.
    ///
    /// Canceling the task does not stop a lookup that is already running.
    ///
    /// - Parameter address: A numeric address.
    /// - Returns: The name, or nil when the address has none.
    public func name(for address: IPv4Address) async -> String? {
        // Blocks its thread too. See `addresses(for:)`.
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.lookUpName(of: address))
            }
        }
    }

    private static func lookUpName(of address: IPv4Address) -> String? {
        var socketAddress = sockaddr_in()
        socketAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        socketAddress.sin_family = sa_family_t(AF_INET)
        // Both are in network byte order.
        socketAddress.sin_addr.s_addr = address.rawValue.withUnsafeBytes { $0.loadUnaligned(as: in_addr_t.self) }
        var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = withUnsafePointer(to: &socketAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getnameinfo(
                    $0, socklen_t(MemoryLayout<sockaddr_in>.size),
                    &text, socklen_t(text.count),
                    nil, 0, NI_NAMEREQD
                )
            }
        }
        guard result == 0 else { return nil }
        return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func lookUp(_ host: String) throws -> [NWEndpoint.Host] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        // One socket type, or every address comes back once per type.
        hints.ai_socktype = SOCK_STREAM
        var first: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &first) == 0 else { throw URLError(.cannotFindHost) }
        defer { freeaddrinfo(first) }

        var addresses: [NWEndpoint.Host] = []
        var next = first
        while let entry = next?.pointee {
            next = entry.ai_next
            // The numeric text keeps the `%zone` that a link-local address needs.
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                entry.ai_addr, entry.ai_addrlen,
                &text, socklen_t(text.count),
                nil, 0, NI_NUMERICHOST
            ) == 0 else { continue }
            let numeric = String(
                decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
                as: UTF8.self
            )
            let address = NWEndpoint.Host(numeric)
            // An unknown zone is dropped without an error, and a link-local
            // address without its interface cannot be reached.
            if host.contains("%"), case .ipv6(let ipv6) = address,
               ipv6.isLinkLocal, ipv6.interface == nil {
                throw URLError(.cannotFindHost)
            }
            addresses.append(address)
        }
        guard !addresses.isEmpty else { throw URLError(.cannotFindHost) }
        return addresses
    }
}
