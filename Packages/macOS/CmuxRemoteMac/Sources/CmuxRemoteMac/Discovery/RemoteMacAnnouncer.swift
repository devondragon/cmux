import dnssd
import Foundation
import OSLog

/// Announces this Mac on the local network while it shows a pairing code.
///
/// This is separate from ``RemoteMacListener``. When macOS refuses the announcement, paired Macs can
/// still connect, and the address can still be typed.
public struct RemoteMacAnnouncer: Sendable {
    /// Receives the answers of one registration.
    private final class Receiver: Sendable {
        let errors: AsyncStream<DNSServiceErrorType>.Continuation

        init(_ errors: AsyncStream<DNSServiceErrorType>.Continuation) { self.errors = errors }
    }

    /// How long a refused announcement waits before the next attempt. macOS refuses the first one
    /// while it is still asking the user, and doesn't say when they have answered.
    private static let retryDelay: Duration = .seconds(5)

    private let type: String
    private let clock: any Clock<Duration>

    /// Makes an announcer that announces nothing yet.
    public init() {
        self.init(type: RemoteMacPairingService.type)
    }

    /// Makes an announcer for another service type, so that a test isn't found by real Macs.
    init(type: String, clock: any Clock<Duration> = ContinuousClock()) {
        self.type = type
        self.clock = clock
    }

    /// Announces until the task is canceled.
    ///
    /// The first announcement makes macOS ask the user for access to the local network.
    ///
    /// - Parameter service: What to announce.
    public func announce(_ service: RemoteMacPairingService) async {
        while !Task.isCancelled {
            for await error in registration(of: service) where error != kDNSServiceErr_NoError {
                Logger(subsystem: "com.devondragon.dmux", category: "remote-mac")
                    .error("This Mac can't be announced: \(error)")
                break
            }
            guard (try? await clock.sleep(for: Self.retryDelay)) != nil else { return }
        }
    }

    /// Registers a service for as long as the stream has a consumer.
    ///
    /// - Returns: The answers, the first of which says whether it worked.
    private func registration(of service: RemoteMacPairingService) -> AsyncStream<DNSServiceErrorType> {
        let (errors, continuation) = AsyncStream<DNSServiceErrorType>.makeStream()
        // dns_sd is a C library, so the callback gets its receiver as a pointer that owns it.
        let receiver = Unmanaged.passRetained(Receiver(continuation))
        let record = service.record.data
        var reference: DNSServiceRef?
        let error = record.withUnsafeBytes { bytes in
            DNSServiceRegister(
                &reference, 0, UInt32(kDNSServiceInterfaceIndexAny), service.name, type,
                RemoteMacPairingService.domain, nil, service.address.port.bigEndian,
                UInt16(bytes.count), bytes.baseAddress,
                { _, _, error, _, _, _, context in
                    guard let context else { return }
                    Unmanaged<Receiver>.fromOpaque(context).takeUnretainedValue().errors.yield(error)
                },
                receiver.toOpaque()
            )
        }
        guard error == kDNSServiceErr_NoError, let reference else {
            receiver.release()
            continuation.yield(error)
            continuation.finish()
            return errors
        }
        // dns_sd calls back on this queue, and nothing may be freed while it does.
        let queue = DispatchQueue(label: "com.devondragon.dmux.remote-mac.announcer")
        nonisolated(unsafe) let registered = (reference: reference, receiver: receiver)
        continuation.onTermination = { _ in
            queue.async {
                DNSServiceRefDeallocate(registered.reference)
                registered.receiver.release()
            }
        }
        let queueError = DNSServiceSetDispatchQueue(reference, queue)
        if queueError != kDNSServiceErr_NoError {
            continuation.yield(queueError)
            continuation.finish()
        }
        return errors
    }
}
