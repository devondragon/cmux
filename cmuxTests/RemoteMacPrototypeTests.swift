#if DEBUG
import CMUXMobileCore
import CmuxAuthRuntime
import CmuxMobileTransport
import CmuxSurfaceCatalogModel
import Foundation
import Network
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: DMX-11 prototype. The listener tests use a real loopback socket,
/// because the TLS handshake is the only thing that keeps strangers out.
@MainActor
@Suite(.serialized)
struct RemoteMacPrototypeTests {
    private let key = Data(repeating: 7, count: 32)

    private func configuration(
        host: String = "127.0.0.1", port: Int = 52_698, key: Data? = nil
    ) -> RemoteMacPrototypeConfiguration {
        RemoteMacPrototypeConfiguration(role: .host, host: host, port: port, key: key ?? self.key)
    }

    private func layouts() -> DeviceWorkspaceLayoutHost {
        DeviceWorkspaceLayoutHost(
            capture: { _ in nil }, apply: { _, _ in }, createTerminal: { _, _, _ in nil }, publish: { _ in },
            notificationCenter: NotificationCenter()
        )
    }

    /// Runs `body` against a listening host on a port no one else is using.
    private func withListener(_ body: (Int) async throws -> Void) async throws {
        for _ in 0 ..< 5 {
            let port = Int.random(in: 40_000 ... 60_000)
            let listener = RemoteMacPrototypeListener(configuration: configuration(port: port), layouts: layouts())
            listener.start()
            defer { listener.stop() }
            for _ in 0 ..< 100 where listener.state == .starting {
                try await Task.sleep(for: .milliseconds(20))
            }
            guard listener.state == .listening(port: port) else { continue }
            try await body(port)
            return
        }
        Issue.record("The listener never started")
    }

    private func route(port: Int) throws -> CmxAttachRoute {
        try CmxAttachRoute(id: "test", kind: .debugLoopback, endpoint: .hostPort(host: "127.0.0.1", port: port))
    }

    private func reply(to method: String, over transport: any CmxByteTransport) async throws -> [String: Any] {
        let request = Data(#"{"id":"1","method":"\#(method)","params":{}}"#.utf8)
        try await transport.send(try MobileSyncFrameCodec.encodeFrame(request))
        var buffer = Data()
        while let chunk = try await transport.receive() {
            buffer.append(chunk)
            if let frame = try MobileSyncFrameCodec.decodeFrames(from: &buffer).first {
                return try #require(JSONSerialization.jsonObject(with: frame) as? [String: Any])
            }
        }
        throw DeviceLinkError.notConnected
    }

    @Test(.timeLimit(.minutes(1)))
    func sharedKeyPeerIsServedWithoutAnAccount() async throws {
        try await withListener { port in
            let transport = try RemoteMacPrototypeTransportFactory(key: key).makeTransport(for: route(port: port))
            try await transport.connect()
            let status = try await reply(to: "mobile.host.status", over: transport)
            #expect(status["ok"] as? Bool == true)
            let result = try #require(status["result"] as? [String: Any])
            #expect((result["mac_device_id"] as? String)?.isEmpty == false)
            // An ordinary request also passes: the handshake is the authorization.
            let workspaces = try await reply(to: "mobile.workspace.list", over: transport)
            #expect((workspaces["error"] as? [String: Any])?["code"] as? String != "unauthorized")
            await transport.close()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func peerWithAnotherKeyIsRefused() async throws {
        try await withListener { port in
            let other = RemoteMacPrototypeTransportFactory(key: Data(repeating: 8, count: 32))
            let transport = try other.makeTransport(for: route(port: port))
            await #expect(throws: (any Error).self) { try await transport.connect() }
            await transport.close()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func unencryptedPeerGetsNoReply() async throws {
        try await withListener { port in
            let transport = try CmxNetworkByteTransport(host: "127.0.0.1", port: port)
            try await transport.connect()
            let answer = try? await reply(to: "mobile.host.status", over: transport)
            #expect(answer == nil)
            await transport.close()
        }
    }

    @Test
    func onlyTailscaleAndLoopbackAddressesAreAllowed() throws {
        try configuration(host: "127.0.0.1").validate()
        try configuration(host: "100.100.1.20").validate()
        for host in ["0.0.0.0", "192.168.1.20", "::", "example.com", ""] {
            #expect(throws: RemoteMacPrototypeConfiguration.LoadError.addressNotAllowed(host)) {
                try configuration(host: host).validate()
            }
        }
        #expect(throws: RemoteMacPrototypeConfiguration.LoadError.invalidKey) {
            try configuration(key: Data([1, 2, 3])).validate()
        }
    }

    @Test
    func configurationFileMustBePrivateAndNamesTheHost() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("client.json")
        let instance = SurfaceDeviceInstanceID(deviceID: UUID().uuidString, tag: "host")
        try configuration().clientConfiguration(hostInstance: instance, hostName: "Main").write(to: url)

        let loaded = try RemoteMacPrototypeConfiguration.load(from: url)
        #expect(loaded.role == .client)
        #expect(loaded.hostInstance == instance)

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #expect(throws: RemoteMacPrototypeConfiguration.LoadError.readableByOthers) {
            try RemoteMacPrototypeConfiguration.load(from: url)
        }
    }

    @Test
    func accountConnectionsStillNeedTheAccountCheck() async throws {
        let request = try MobileHostRPCEnvelope.decodeRequest(Data(#"{"id":"1","method":"workspace.list","params":{}}"#.utf8)).get()
        let denied = MobileHostRPCResult.failure(MobileHostRPCError(code: "unauthorized", message: ""))
        let bearer = await MobileHostService.connectionAuthorizationError(
            for: request, authorization: .stackBearer, stackAuthorization: { _ in denied }
        )
        #expect(bearer != nil)
        let paired = await MobileHostService.connectionAuthorizationError(
            for: request, authorization: .pairedMac, stackAuthorization: { _ in denied }
        )
        #expect(paired == nil)
    }

    /// The app syncs settings each time it comes to the front, with iPhone pairing off.
    @Test(arguments: [false, true])
    func settingsSyncKeepsThePairedMacUnlessRemoteControlIsBanned(banned: Bool) async throws {
        MobileRemoteControlPolicy.overrideForTesting = banned
        defer { MobileRemoteControlPolicy.overrideForTesting = nil }
        let registry = MobileHostConnectionRegistry.shared
        let paired = UUID(), phone = UUID()
        for (id, authorization) in [(paired, MobileHostConnectionAuthorizationContext.pairedMac), (phone, .stackBearer)] {
            #expect(registry.insert(idleConnection(id: id), id: id, authorization: authorization, limit: 50))
        }
        defer { registry.remove(id: paired); registry.remove(id: phone) }

        MobileHostService(runtime: PairingOffRuntime()).syncToSettings()

        #expect((registry.connection(id: paired) != nil) == !banned)
        #expect(registry.connection(id: phone) == nil)
    }

    private func idleConnection(id: UUID) -> MobileHostConnection {
        MobileHostConnection(
            id: id,
            transport: CmxNetworkByteTransport(acceptedConnection: NWConnection(host: "127.0.0.1", port: 9, using: .tcp)),
            authorizeRequest: { _ in nil }, onAuthorizedRequest: { _ in }, handleRequest: { _ in .ok([:]) }, onClose: { _ in }
        )
    }

    @Test
    func typingDelaySummaryReportsMedianAndTail() throws {
        let summary = try #require(RemoteMacTypingDelay.Summary(milliseconds: (1 ... 100).map(Double.init).shuffled()))
        #expect(summary.medianMilliseconds == 50)
        #expect(summary.p95Milliseconds == 95)
        #expect(summary.maximumMilliseconds == 100)
        #expect(RemoteMacTypingDelay.Summary(milliseconds: []) == nil)
    }
}

/// The state of an app whose iPhone pairing is off, the default for dmux.
@MainActor
private final class PairingOffRuntime: MobileHostPairingRuntime {
    let isNetworkingAllowed = false
    let listenerState = MobileHostListenerState()
    func configure(auth: AuthCoordinator) {}
    func applyManagedNetworkingPolicy() async {}
    func prepareForStop() {}
    func stopHost() async {}
    func foreground() async {}
    func listenerStateUpdates() -> AsyncStream<MobileHostListenerState> { AsyncStream { $0.finish() } }
}
#endif
