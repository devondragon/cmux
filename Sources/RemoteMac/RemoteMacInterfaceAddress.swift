import Darwin

/// Fork: one address of one of this Mac's network interfaces.
struct RemoteMacInterfaceAddress: Equatable, Sendable {
    /// The interface, such as `en0` or `utun4`.
    let interface: String
    /// The numeric address, without a `%zone`.
    let address: String

    /// Lists the addresses of the interfaces that are up. This contacts nobody.
    static func all() -> [RemoteMacInterfaceAddress] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { entry in
            guard entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  let address = entry.pointee.ifa_addr,
                  [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)) else { return nil }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST
            ) == 0 else { return nil }
            return RemoteMacInterfaceAddress(
                interface: String(cString: entry.pointee.ifa_name),
                address: String(String(cString: text).prefix { $0 != "%" })
            )
        }
    }
}
