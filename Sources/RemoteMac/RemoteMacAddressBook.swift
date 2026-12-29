import CmuxRemoteMac
import Foundation
import Network
import Observation

/// Fork: this Mac's addresses as last read, for the settings page.
///
/// The name of the Tailscale address comes from the Mac's name server, which can take many seconds
/// or never answer. So the other addresses don't wait for it.
@MainActor
@Observable
final class RemoteMacAddressBook {
    /// Empty until the first read.
    private(set) var current = RemoteMacLocalAddresses(localHostName: nil, interfaces: [])

    @ObservationIgnored private let read: @Sendable () -> RemoteMacLocalAddresses
    @ObservationIgnored private let findName: @Sendable (String) async -> String?
    @ObservationIgnored private let networkChanges: @Sendable () -> AsyncStream<Void>
    /// The latest lookup of the name. The ones before it are canceled, so their answers don't count.
    @ObservationIgnored private var nameLookup: Task<Void, Never>?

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
        var new = await Task.detached(priority: .userInitiated) { [read] in read() }.value
        // The known name stays until the new lookup is over, but only for the same address.
        if new.tailscaleAddress == current.tailscaleAddress { new.tailscaleName = current.tailscaleName }
        if new != current { current = new }
        lookUpName()
    }

    /// Starts to look up the name of the current Tailscale address. Nothing waits for the answer.
    private func lookUpName() {
        nameLookup?.cancel()
        nameLookup = nil
        guard let address = current.tailscaleAddress else { return }
        nameLookup = Task { [weak self, findName] in
            let name = await findName(address)
            guard !Task.isCancelled, let self else { return }
            if current.tailscaleName != name { current.tailscaleName = name }
        }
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
