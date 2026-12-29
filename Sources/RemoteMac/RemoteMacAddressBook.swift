import CmuxRemoteMac
import Foundation
import Network
import Observation

/// Fork: this Mac's addresses as last read, for the settings page.
///
/// The name of the Tailscale address comes from the Mac's name server, which can take many seconds
/// or never answer. So the other addresses don't wait for it. It may also not know the name yet when
/// the address has just appeared, so it is asked up to three times.
@MainActor
@Observable
final class RemoteMacAddressBook {
    /// How long to wait before each further attempt to find the name. The name server doesn't announce
    /// that it knows a new name, so there is nothing else to wait for.
    private static let retryDelays: [Duration] = [.seconds(2), .seconds(10)]

    /// Empty until the first read.
    private(set) var current = RemoteMacLocalAddresses(localHostName: nil, interfaces: [])

    @ObservationIgnored private let read: @Sendable () -> RemoteMacLocalAddresses
    @ObservationIgnored private let findName: @Sendable (String) async -> String?
    @ObservationIgnored private let wait: @Sendable (Duration) async -> Void
    @ObservationIgnored private let networkChanges: @Sendable () -> AsyncStream<Void>
    /// The latest lookup of the name, with its further attempts. The ones before it are canceled, so
    /// their answers don't count.
    @ObservationIgnored private var nameLookup: Task<Void, Never>?

    /// - Parameters:
    ///   - read: Reads the addresses. It is called off the main actor.
    ///   - findName: Finds the name of a Tailscale address. It may take many seconds.
    ///   - wait: Waits before the name is looked up again. It may end early when the task is canceled.
    ///   - networkChanges: Yields when the network has changed.
    init(
        read: @escaping @Sendable () -> RemoteMacLocalAddresses = { .current() },
        findName: @escaping @Sendable (String) async -> String? = { await RemoteMacTailscaleName().find(for: $0) },
        wait: @escaping @Sendable (Duration) async -> Void = { try? await ContinuousClock().sleep(for: $0) },
        networkChanges: @escaping @Sendable () -> AsyncStream<Void> = { RemoteMacAddressBook.pathChanges() }
    ) {
        self.read = read
        self.findName = findName
        self.wait = wait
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
        // Another `follow()` may have published something newer by now.
        guard !Task.isCancelled else { return }
        // The known name stays until the last attempt of the new lookup, but only for the same address.
        if new.tailscaleAddress == current.tailscaleAddress { new.tailscaleName = current.tailscaleName }
        if new != current { current = new }
        lookUpName()
    }

    /// Starts to look up the name of the current Tailscale address, and tries again if there is none.
    /// Nothing waits for the answer.
    private func lookUpName() {
        nameLookup?.cancel()
        nameLookup = nil
        guard let address = current.tailscaleAddress else { return }
        nameLookup = Task { [weak self, findName, wait] in
            var name = await findName(address)
            for delay in Self.retryDelays where name == nil {
                guard !Task.isCancelled else { return }
                await wait(delay)
                guard !Task.isCancelled else { return }
                name = await findName(address)
            }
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
