import CMUXMobileCore
import CmuxIrohTransport
import CmuxRemoteMac

/// Fork: makes the connections to one paired host.
///
/// The pairing is read again for each dial. So a changed address counts from the next attempt, and
/// a host whose pairing is gone can't be dialed. The protocol is the shared way to choose a
/// transport while connecting, and nothing in it depends on Iroh.
struct RemoteMacTransportProvider: CmxIrohDeferredTransportProviding {
    let id: RemoteMacID
    let store: PairedMacStore
    let dialer: any RemoteMacDialing

    func transport(for request: CmxByteTransportRequest) async throws -> any CmxByteTransport {
        guard let host = try await store.pairings().hosts.first(where: { $0.id == id }) else {
            throw RemoteMacConnectionError.notPaired
        }
        return dialer.transport(to: host)
    }
}
