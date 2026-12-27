import Darwin

/// Where to reach another Mac: a host name or numeric address, and a port.
///
/// The address only locates a Mac. Its key identifies it, so an address can be
/// edited without pairing again.
public struct RemoteMacAddress: Hashable, Codable, Sendable {
    /// The port a host listens on unless its settings name another.
    ///
    /// It is below the range macOS hands out on its own.
    public static let defaultPort: UInt16 = 47611

    /// A host name or a numeric address, without brackets.
    public let host: String
    /// The TCP port.
    public let port: UInt16

    /// Makes an address from parts that are already known to be good.
    ///
    /// - Parameters:
    ///   - host: A host name or a numeric address, without brackets.
    ///   - port: The TCP port.
    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    /// Reads what a person typed, or returns nil when it is not an address.
    ///
    /// Accepts a host name or numeric address with an optional `:port`. An IPv6
    /// address needs brackets to carry a port. Space around the text is ignored.
    ///
    /// - Parameter typed: The text, such as `studio.local` or `[fd00::1]:5000`.
    public init?(typed: String) {
        var text = Substring(typed)
        while text.first?.isWhitespace == true { text = text.dropFirst() }
        while text.last?.isWhitespace == true { text = text.dropLast() }

        let host: Substring
        var digits: Substring?
        if text.first == "[" {
            guard let end = text.firstIndex(of: "]") else { return nil }
            host = text[text.index(after: text.startIndex)..<end]
            let rest = text[text.index(after: end)...]
            if !rest.isEmpty {
                guard rest.first == ":" else { return nil }
                digits = rest.dropFirst()
            }
            guard Self.isIPv6(host) else { return nil }
        } else {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            if parts.count > 2 {
                // Two colons or more can only be an IPv6 address without a port.
                host = text
                guard Self.isIPv6(host) else { return nil }
            } else {
                host = parts.first ?? ""
                if parts.count == 2 { digits = parts[1] }
                guard Self.isName(host) else { return nil }
            }
        }

        var port = Self.defaultPort
        if let digits {
            // `UInt16` alone would also read a leading plus sign.
            guard digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = UInt16(digits), number > 0 else { return nil }
            port = number
        }
        self.init(host: String(host), port: port)
    }

    /// The text to show, which ``init(typed:)`` reads back.
    ///
    /// The default port is left out. An IPv6 address gets brackets when a port
    /// follows it.
    public var display: String {
        guard port != Self.defaultPort else { return host }
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    /// Whether the text has the characters of a host name or an IPv4 address.
    private static func isName(_ text: Substring) -> Bool {
        text.utf8.count <= 253
            && text.contains { $0.isASCII && ($0.isLetter || $0.isNumber) }
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._".contains($0)) }
    }

    /// Whether the text is a numeric IPv6 address, with or without a `%zone`.
    private static func isIPv6(_ text: Substring) -> Bool {
        let parts = text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2, !isName(parts[1]) { return false }
        var address = in6_addr()
        return inet_pton(AF_INET6, String(parts.first ?? ""), &address) == 1
    }
}
