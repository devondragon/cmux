import CmuxRemoteMac
import Foundation
import Network
import Observation

/// Fork: this Mac's addresses as last read, for the settings page.
@MainActor
@Observable
final class RemoteMacAddressBook {
    /// Empty until the first read.
    private(set) var current = RemoteMacLocalAddresses(localHostName: nil, interfaces: [])

    @ObservationIgnored private let read: @Sendable () -> RemoteMacLocalAddresses
    @ObservationIgnored private let findName: @Sendable (String) async -> String?
    @ObservationIgnored private let networkChanges: @Sendable () -> AsyncStream<Void>

    /// - Parameters:
    ///   - read: Reads the addresses. It is called off the main actor.
    ///   - findName: Finds the name of a Tailscale address. It may take many seconds.
    ///   - networkChanges: Yields when the network has changed.
    init(
        read: @escaping @Sendable () -> RemoteMacLocalAddresses = { .current() },
        findName: @escaping @Sendable (String) async -> String? = { await RemoteMacTailscaleName().find(for: $0) },
        networkChanges: @escaping @Sendable () -> AsyncStream<Void> = { RemoteMacAddressBook.pathChanges() }
    ) {
        self.read = read
        self.findName = findName
        self.networkChanges = networkChanges
    }

    /// Reads the addresses now and after each change of the network, until the task is canceled.
    func follow() async {
        let changes = networkChanges()
        await update()
        for await _ in changes { await update() }
    }

    private func update() async {
        let new = await Task.detached(priority: .userInitiated) { [read] in read() }.value
        if new != current { current = new }
    }

    nonisolated static func pathChanges() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { _ in continuation.yield() }
            continuation.onTermination = { _ in monitor.cancel() }
            // The monitor needs a queue for its callbacks.
            monitor.start(queue: DispatchQueue(label: "com.devondragon.dmux.remote-mac-addresses", qos: .utility))
        }
    }
}
