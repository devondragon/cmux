import Foundation

/// What the Remote Macs page can ask the app to do.
///
/// The defaults do nothing, so a host that doesn't offer the feature shows it turned off.
/// None of these has a CLI command, a socket method or a config key, because agents can use those.
@MainActor
public struct RemoteMacsSettingsActions {
    /// Sends the current state at once, and then every change.
    public var updates: () -> AsyncStream<RemoteMacsSettingsSnapshot>
    /// Turns connections from paired Macs on or off.
    public var setAllowed: (Bool) async -> Void
    /// Changes the port. It is always from 1024 to 65535.
    public var setPort: (Int) async -> Void
    /// Makes a pairing code, which replaces the current one.
    public var startPairing: () async -> RemoteMacsPairingOffer
    /// Ends the current code. Also called when there is none.
    public var cancelPairing: () async -> Void
    /// Sends the name of each Mac that pairs from now on. It must not end while the app runs.
    public var pairedNames: () -> AsyncStream<String>
    /// Ends a Mac's access to this one. Takes ``RemoteMacsSettingsSnapshot/Laptop/id`` and returns
    /// a message to show, or nil.
    public var removeLaptop: (String) async -> String?
    /// Ends this Mac's access to another. Takes ``RemoteMacsSettingsSnapshot/Host/id`` and returns
    /// a message to show, or nil.
    public var removeHost: (String) async -> String?
    /// Opens the window that connects to another Mac.
    public var showConnectWindow: () -> Void

    /// Creates the actions. Each default does nothing.
    ///
    /// - Parameters:
    ///   - updates: Sends the state of the page.
    ///   - setAllowed: Turns connections on or off.
    ///   - setPort: Changes the port.
    ///   - startPairing: Makes a pairing code.
    ///   - cancelPairing: Ends the current code.
    ///   - pairedNames: Sends the names of Macs that pair.
    ///   - removeLaptop: Removes a Mac that can connect to this one.
    ///   - removeHost: Removes a Mac that this one can connect to.
    ///   - showConnectWindow: Opens the window that connects to another Mac.
    public init(
        updates: @escaping () -> AsyncStream<RemoteMacsSettingsSnapshot> = { AsyncStream { $0.finish() } },
        setAllowed: @escaping (Bool) async -> Void = { _ in },
        setPort: @escaping (Int) async -> Void = { _ in },
        startPairing: @escaping () async -> RemoteMacsPairingOffer = { .unavailable("") },
        cancelPairing: @escaping () async -> Void = {},
        pairedNames: @escaping () -> AsyncStream<String> = { AsyncStream { $0.finish() } },
        removeLaptop: @escaping (String) async -> String? = { _ in nil },
        removeHost: @escaping (String) async -> String? = { _ in nil },
        showConnectWindow: @escaping () -> Void = {}
    ) {
        self.updates = updates
        self.setAllowed = setAllowed
        self.setPort = setPort
        self.startPairing = startPairing
        self.cancelPairing = cancelPairing
        self.pairedNames = pairedNames
        self.removeLaptop = removeLaptop
        self.removeHost = removeHost
        self.showConnectWindow = showConnectWindow
    }
}

public extension SettingsHostActions {
    /// Actions that do nothing, for a host that doesn't offer the feature.
    func remoteMacsSettingsActions() -> RemoteMacsSettingsActions { RemoteMacsSettingsActions() }
}
