import CmuxSettings

/// Fork: what an organization's policies allow between paired Macs, as they are at the moment of asking.
struct RemoteMacPolicy: Sendable {
    var managed = ManagedDevicePolicy()

    /// Whether other Macs may connect to this one. `DisableRemoteControl` and
    /// `DisableIncomingDeviceAccess` forbid it.
    var allowsAccepting: Bool { !managed.isIncomingDeviceAccessDisabled }

    /// Whether this Mac may connect to others. `DisableDeviceDiscovery`, `DisableRemoteConnections`,
    /// `DisableRemoteControl` and `DisableIrohNetworking` forbid it.
    var allowsConnecting: Bool { !managed.isDeviceDiscoveryDisabled }
}
