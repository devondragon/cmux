#if DEBUG
import CmuxCloud
import CmuxMobileTransport
import Foundation
import Network
import OSLog

nonisolated private let remoteMacListenerLog = Logger(subsystem: "dev.cmux", category: "remote-mac-prototype")

/// Fork: accepts the other Mac on one address and serves it the same requests
/// the account-based device link serves. Only a peer that finished the
/// shared-key handshake reaches request handling.
@MainActor
final class RemoteMacPrototypeListener {
    enum State: Equatable {
        case stopped
        case starting
        case listening(port: Int)
        case failed(String)
    }

    private let configuration: RemoteMacPrototypeConfiguration
    private let layouts: DeviceWorkspaceLayoutHost
    private let clock: any Clock<Duration>
    // Network.framework requires a callback queue; callbacks only hop to the main actor.
    private let queue = DispatchQueue(label: "dev.cmux.remote-mac-prototype.listener")
    private var listener: NWListener?
    private var restartTask: Task<Void, Never>?
    /// Keeps App Nap off while this Mac accepts connections. In the background,
    /// a napping host took 2 to 5 seconds to answer each keystroke. This
    /// doesn't stop the Mac from sleeping.
    private var activity: (any NSObjectProtocol)?
    /// Peers still proving the key, by address. They get no slot in the
    /// registry that iPhone connections share. Each address can have only a few
    /// waiting, so one silent device can't keep the other Mac out.
    private var pendingHandshakesByHost: [String: Int] = [:]
    var pendingHandshakes: Int { pendingHandshakesByHost.values.reduce(0, +) }
    static let maximumPendingHandshakes = 8
    static let maximumPendingHandshakesPerHost = 2
    private let handshakeTimeoutNanoseconds: UInt64
    private(set) var state: State = .stopped

    init(
        configuration: RemoteMacPrototypeConfiguration,
        layouts: DeviceWorkspaceLayoutHost,
        handshakeTimeoutNanoseconds: UInt64 = 5_000_000_000,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.configuration = configuration
        self.layouts = layouts
        self.handshakeTimeoutNanoseconds = handshakeTimeoutNanoseconds
        self.clock = clock
    }

    func start() {
        guard listener == nil else { return }
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Accepting connections from another Mac"
            )
        }
        state = .starting
        do {
            guard let port = NWEndpoint.Port(rawValue: UInt16(exactly: configuration.port) ?? 0) else {
                throw RemoteMacPrototypeConfiguration.LoadError.invalidPort
            }
            let parameters = RemoteMacPrototypeTransportFactory(key: configuration.key).parameters()
            parameters.allowLocalEndpointReuse = true
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(configuration.host), port: port)
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, self.listener === listener else { return }
                    self.handle(state)
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self, self.listener != nil else {
                        connection.cancel()
                        return
                    }
                    self.serve(connection)
                }
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            fail(String(describing: error))
        }
    }

    func stop() {
        restartTask?.cancel()
        restartTask = nil
        listener?.cancel()
        listener = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        state = .stopped
    }

    private func handle(_ next: NWListener.State) {
        switch next {
        case .ready:
            state = .listening(port: configuration.port)
            remoteMacListenerLog.info("remote Mac prototype listening on port \(self.configuration.port)")
        case .failed(let error):
            fail(String(describing: error))
        case .waiting(let error):
            // The Tailscale address is missing until Tailscale connects.
            fail(String(describing: error))
        case .setup, .cancelled:
            break
        @unknown default:
            break
        }
    }

    private func fail(_ message: String) {
        listener?.cancel()
        listener = nil
        state = .failed(message)
        remoteMacListenerLog.error("remote Mac prototype listener failed: \(message, privacy: .public)")
        restartTask?.cancel()
        // A deliberate retry delay: the address returns when the network does.
        restartTask = Task { [weak self, clock] in
            guard (try? await clock.sleep(for: .seconds(5))) != nil else { return }
            self?.start()
        }
    }

    private func serve(_ connection: NWConnection) {
        guard case .hostPort(let address, _) = connection.endpoint else {
            connection.cancel()
            return
        }
        let host = String(describing: address)
        guard pendingHandshakes < Self.maximumPendingHandshakes,
              pendingHandshakesByHost[host, default: 0] < Self.maximumPendingHandshakesPerHost,
              !MobileRemoteControlPolicy.isDisabled,
              let transport = try? CmxNetworkByteTransport(
                  acceptedConnection: connection,
                  maximumReceiveLength: CmxNetworkByteTransport.defaultMaximumReceiveLength,
                  connectTimeoutNanoseconds: handshakeTimeoutNanoseconds
              ) else {
            connection.cancel()
            return
        }
        let layouts = layouts
        pendingHandshakesByHost[host, default: 0] += 1
        Task {
            let proved = (try? await transport.connect()) != nil
            let waiting = pendingHandshakesByHost[host, default: 1] - 1
            pendingHandshakesByHost[host] = waiting > 0 ? waiting : nil
            guard proved else {
                await transport.close()
                return
            }
            _ = await MobileHostService.acceptTransport(
                transport,
                authorization: .pairedMac,
                hostDeviceID: MobileHostIdentity.deviceID(),
                peerRequestHandler: { request in await layouts.handle(request) },
                isCurrent: { [weak self] in await self?.listener != nil }
            )
        }
    }
}
#endif
