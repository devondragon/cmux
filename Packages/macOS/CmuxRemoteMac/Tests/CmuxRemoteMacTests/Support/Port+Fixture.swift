import Network

extension NWEndpoint.Port {
    /// A port for a listener in a test. Try another when it is in use.
    ///
    /// The port that macOS picks for a listener comes from the range that it also hands to
    /// clients, one after the other. A closed connection keeps its host's port busy for 30
    /// seconds, and a later client that is given this port fails with "Address already in use".
    /// Repeated runs hit that often, so listeners stay below the range and below dmux's own port.
    static func forListener() -> NWEndpoint.Port {
        NWEndpoint.Port(integerLiteral: .random(in: 30_000..<47_000))
    }
}
