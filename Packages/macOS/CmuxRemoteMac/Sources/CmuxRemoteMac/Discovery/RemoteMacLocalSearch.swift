import Foundation
import Network
import OSLog

/// Looks for Macs that show a pairing code on the local network, with Bonjour.
///
/// The first search makes macOS ask the user for access to the local network.
public struct RemoteMacLocalSearch: RemoteMacLocalSearching {
    /// How long a search that can't run waits before it starts again. macOS refuses the first one
    /// while it is still asking the user, and doesn't say when they have answered.
    private static let retryDelay: Duration = .seconds(5)

    private let type: String
    private let clock: any Clock<Duration>

    /// Makes a search that hasn't started.
    public init() {
        self.init(type: RemoteMacPairingService.type)
    }

    /// Makes a search for another service type, so that a test doesn't meet real hosts.
    init(type: String, clock: any Clock<Duration> = ContinuousClock()) {
        self.type = type
        self.clock = clock
    }

    /// Searches until the stream has no consumer any more.
    ///
    /// - Returns: What changes from now on.
    public func events() -> AsyncStream<RemoteMacLocalSearchEvent> {
        AsyncStream { continuation in
            let task = Task {
                while !Task.isCancelled {
                    for await event in attempt() { continuation.yield(event) }
                    guard (try? await clock.sleep(for: Self.retryDelay)) != nil else { break }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Searches until that fails.
    private func attempt() -> AsyncStream<RemoteMacLocalSearchEvent> {
        AsyncStream { continuation in
            let browser = NWBrowser(
                for: .bonjourWithTXTRecord(type: type, domain: RemoteMacPairingService.domain), using: .tcp
            )
            browser.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    continuation.yield(.isDenied(false))
                case let .waiting(error), let .failed(error):
                    Logger(subsystem: "com.devondragon.dmux", category: "remote-mac")
                        .error("Looking for Macs failed: \(String(describing: error), privacy: .public)")
                    if error == .dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied)) { continuation.yield(.isDenied(true)) }
                    continuation.finish()
                default:
                    break
                }
            }
            browser.browseResultsChangedHandler = { results, _ in
                continuation.yield(.candidates(results.compactMap(Self.candidate)))
            }
            continuation.onTermination = { _ in browser.cancel() }
            // Network.framework requires a callback queue. The callbacks only fill the stream.
            browser.start(queue: DispatchQueue(label: "com.devondragon.dmux.remote-mac.search"))
        }
    }

    private static func candidate(_ result: NWBrowser.Result) -> RemoteMacCandidate? {
        guard case let .service(name, _, _, _) = result.endpoint, case let .bonjour(record) = result.metadata,
              let service = RemoteMacPairingService(name: name, record: record) else { return nil }
        return RemoteMacCandidate(name: service.name, address: service.address, source: .localNetwork)
    }
}
