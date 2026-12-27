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
    /// An IPv4 address must be four decimal parts without leading zeros, so a
    /// host whose last label is a number in any other shape is refused.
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
                guard Self.isName(host),
                      !Self.endsInNumber(host) || Self.isStrictIPv4(host) else { return nil }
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

    /// Whether the last label of a host is a decimal or `0x` hex number.
    ///
    /// The system reads such a host as an IPv4 address, in shapes like `10.1`.
    private static func endsInNumber(_ host: Substring) -> Bool {
        guard let label = host.split(separator: ".").last else { return false }
        if label.hasPrefix("0x") || label.hasPrefix("0X") {
            return label.dropFirst(2).allSatisfy(\.isHexDigit)
        }
        return label.allSatisfy(\.isNumber)
    }

    /// Whether the text is four decimal parts from 0 to 255 without leading zeros.
    private static func isStrictIPv4(_ text: Substring) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        // `UInt8` accepts `05`, so the number has to read back as it was typed.
        return parts.count == 4 && parts.allSatisfy { part in
            UInt8(part).map { String($0) == part } ?? false
        }
    }

    /// Whether the text is a numeric IPv6 address, with or without a `%zone`.
    private static func isIPv6(_ text: Substring) -> Bool {
        let parts = text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2, !isName(parts[1]) { return false }
        let numeric = parts.first ?? ""
        // `inet_pton` stops at a NUL and would ignore whatever follows it.
        guard numeric.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == ":" || $0 == ".") }) else {
            return false
        }
        var address = in6_addr()
        return inet_pton(AF_INET6, String(numeric), &address) == 1
    }
}
