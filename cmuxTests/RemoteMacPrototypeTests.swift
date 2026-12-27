#if DEBUG
import CMUXMobileCore
import CmuxAuthRuntime
import CmuxCloud
import CmuxMobileTransport
import CmuxSettings
import CmuxSurfaceCatalogModel
import Foundation
import Network
import os
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

extension MobileHostAuthorizationTests {
    /// Fork: DMX-11 prototype. The listener tests use a real loopback socket,
    /// because the TLS handshake is the only thing that keeps strangers out.
    /// Nested so they never overlap a test that clears the shared connection registry.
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
            try await withRunningListener { _, port in try await body(port) }
        }

        private func withRunningListener(
            handshakeTimeoutNanoseconds: UInt64 = 5_000_000_000,
            _ body: (RemoteMacPrototypeListener, Int) async throws -> Void
        ) async throws {
            for _ in 0 ..< 5 {
                let port = Int.random(in: 40_000 ... 60_000)
                let listener = RemoteMacPrototypeListener(
                    configuration: configuration(port: port), layouts: layouts(),
                    handshakeTimeoutNanoseconds: handshakeTimeoutNanoseconds
                )
                listener.start()
                defer { listener.stop() }
                for _ in 0 ..< 100 where listener.state == .starting {
                    try await Task.sleep(for: .milliseconds(20))
                }
                guard listener.state == .listening(port: port) else { continue }
                try await body(listener, port)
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
            #expect(throws: RemoteMacPrototypeConfiguration.LoadError.notPrivate) {
                try RemoteMacPrototypeConfiguration.load(from: url)
            }

            // Writing again replaces the exposed file with a private one.
            try configuration().clientConfiguration(hostInstance: instance, hostName: "Main").write(to: url)
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o600)
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["client.json"])

            let link = directory.appendingPathComponent("link.json")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
            #expect(throws: RemoteMacPrototypeConfiguration.LoadError.unreadable(ELOOP)) {
                try RemoteMacPrototypeConfiguration.load(from: link)
            }
        }

        /// Peers without the key must not use the connection slots iPhones share,
        /// and are dropped even if they never hang up.
        @Test(.timeLimit(.minutes(1)))
        func silentPeersTakeNoSharedConnectionSlots() async throws {
            try await withRunningListener(handshakeTimeoutNanoseconds: 1_000_000_000) { listener, port in
                let before = MobileHostConnectionRegistry.shared.count
                var strangers: [CmxNetworkByteTransport] = []
                for _ in 0 ..< 8 {
                    let stranger = try CmxNetworkByteTransport(host: "127.0.0.1", port: port)
                    try await stranger.connect()
                    strangers.append(stranger)
                }
                for _ in 0 ..< 50 where listener.pendingHandshakes < RemoteMacPrototypeListener.maximumPendingHandshakesPerHost {
                    try await Task.sleep(for: .milliseconds(10))
                }
                #expect(listener.pendingHandshakes == RemoteMacPrototypeListener.maximumPendingHandshakesPerHost)
                #expect(MobileHostConnectionRegistry.shared.count == before)

                for _ in 0 ..< 600 where listener.pendingHandshakes > 0 {
                    try await Task.sleep(for: .milliseconds(10))
                }
                #expect(listener.pendingHandshakes == 0)
                let transport = try RemoteMacPrototypeTransportFactory(key: key).makeTransport(for: route(port: port))
                try await transport.connect()
                #expect(try await reply(to: "mobile.host.status", over: transport)["ok"] as? Bool == true)
                await transport.close()
                for stranger in strangers { await stranger.close() }
            }
        }

        /// The whole client path, ending when a policy bans the link.
        @Test(.timeLimit(.minutes(1)))
        func clientLinkWorksWithoutAnAccountUntilPolicyBansIt() async throws {
            try await withListener { port in
                let host = SurfaceDeviceInstanceID(deviceID: MobileHostIdentity.deviceID(), tag: MobileHostIdentity.instanceTag())
                let client = configuration(port: port).clientConfiguration(hostInstance: host, hostName: "Main")
                let grant = try RemoteMacPrototypeGrant(configuration: client)
                let record = DeviceDirectoryRecord(
                    instance: host, deviceName: "Main", platform: "mac", bundleID: nil, presenceState: .unknown,
                    isPaired: true, lastSeenAt: nil, routes: [grant.route], ownerUserID: nil, accountTrust: .sameAccount
                )
                let allowed = OSAllocatedUnfairLock(initialState: true)
                let link = DeviceLink(
                    record: record,
                    runtime: DeviceLinkRuntime(
                        sharedKeyTransport: RemoteMacPrototypeTransportFactory(
                            key: key, isAllowed: { allowed.withLock { $0 } }
                        ),
                        routeSelector: DeviceRouteSelector(allowsDebugLoopback: true, allowsLegacyTailscale: false)
                    ),
                    authorization: grant,
                    isAllowed: { true }
                )
                let center = NotificationCenter()
                let policy = RemoteMacPrototype.stop(link, whenBannedIn: center) { allowed.withLock { $0 } }
                defer { policy.cancel(); link.stop() }
                link.update(record: record)
                for _ in 0 ..< 500 where !link.isConnected {
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(link.isConnected, "\(String(describing: link.lastFailure))")
                let status = try await link.request("mobile.host.status")
                #expect(status["mac_device_id"] as? String == host.deviceID)

                center.post(name: ManagedDevicePolicy.didChangeNotification, object: nil)
                try await Task.sleep(for: .milliseconds(50))
                #expect(link.isConnected)
                allowed.withLock { $0 = false }
                center.post(name: ManagedDevicePolicy.didChangeNotification, object: nil)
                for _ in 0 ..< 100 where link.isConnected {
                    try await Task.sleep(for: .milliseconds(10))
                }
                #expect(link.phase == .idle)

                // Retry in a mirrored pane refreshes the link.
                link.refresh()
                for _ in 0 ..< 50 where !link.isConnected {
                    try await Task.sleep(for: .milliseconds(10))
                }
                #expect(!link.isConnected)
            }
        }

        @Test(.timeLimit(.minutes(1)))
        func waitingForAnEchoEndsWithoutOne() async {
            let (silent, continuation) = AsyncStream<DeviceTerminalEvent>.makeStream()
            #expect(await RemoteMacTypingDelay.firstBytes(in: silent, within: .milliseconds(50)) == false)
            continuation.finish()

            let (echo, echoContinuation) = AsyncStream<DeviceTerminalEvent>.makeStream()
            echoContinuation.yield(.updated(columns: 80, rows: 24))
            echoContinuation.yield(.bytes(sequence: 0, data: Data("x".utf8)))
            #expect(await RemoteMacTypingDelay.firstBytes(in: echo, within: .seconds(30)))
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

        @Test
        func typingDelaySummaryReportsMedianAndTail() throws {
            let summary = try #require(RemoteMacTypingDelay.Summary(milliseconds: (1 ... 100).map(Double.init).shuffled()))
            #expect(summary.medianMilliseconds == 50)
            #expect(summary.p95Milliseconds == 95)
            #expect(summary.maximumMilliseconds == 100)
            #expect(RemoteMacTypingDelay.Summary(milliseconds: []) == nil)
        }
    }
}

/// These clear the shared connection registry, so they run in the suite that
/// serializes every other test of it.
extension MobileHostAuthorizationTests {
    /// The app syncs settings each time it comes to the front, with iPhone pairing off.
    @MainActor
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

        MobileHostService(runtime: PairingRuntime(isNetworkingAllowed: false)).syncToSettings()

        #expect((registry.connection(id: paired) != nil) == !banned)
        #expect(registry.connection(id: phone) == nil)
    }

    @MainActor
    private func idleConnection(id: UUID) -> MobileHostConnection {
        MobileHostConnection(
            id: id,
            transport: CmxNetworkByteTransport(acceptedConnection: NWConnection(host: "127.0.0.1", port: 9, using: .tcp)),
            authorizeRequest: { _ in nil }, onAuthorizedRequest: { _ in }, handleRequest: { _ in .ok([:]) }, onClose: { _ in }
        )
    }

    /// A Mac redials with the same client ID before the host notices that the
    /// old connection died.
    @MainActor
    @Test func lateCloseOfTheOldConnectionKeepsTheReconnectedMacsSize() {
        let service = MobileHostService.shared, controller = TerminalController.shared
        service.debugResetMobileLifecycleStateForTesting()
        let old = UUID(), new = UUID(), surfaceID = UUID()
        controller.mobileViewportReportsBySurfaceID[surfaceID] = [
            "mac-laptop": TerminalController.MobileViewportReport(columns: 88, rows: 36, updatedAt: Date(), sticky: true)
        ]
        defer {
            controller.mobileViewportReportsBySurfaceID[surfaceID] = nil
            service.debugResetMobileLifecycleStateForTesting()
        }
        service.debugRecordClientIDForTesting("mac-laptop", connectionID: old)
        service.debugRecordClientIDForTesting("mac-laptop", connectionID: new)
        controller.mobileViewportReportsBySurfaceID[surfaceID]?["mac-laptop"]?.updatedAt = Date()

        service.debugRemoveConnectionForTesting(id: old)
        #expect(controller.mobileViewportReportsBySurfaceID[surfaceID]?["mac-laptop"] != nil)
        service.debugRemoveConnectionForTesting(id: new)
        #expect(controller.mobileViewportReportsBySurfaceID[surfaceID]?["mac-laptop"] == nil)
    }

    /// The device left one terminal while it was offline, so no clear arrived,
    /// and a relaunched phone app counts its generations from 1 again.
    @MainActor
    @Test func lateCloseClearsWhatTheReconnectedDeviceNoLongerShows() {
        let service = MobileHostService.shared, controller = TerminalController.shared
        service.debugResetMobileLifecycleStateForTesting()
        let old = UUID(), new = UUID(), left = UUID(), shown = UUID()
        let before = Date().addingTimeInterval(-60), after = Date().addingTimeInterval(60)
        for (surfaceID, date) in [(left, before), (shown, after)] {
            controller.mobileViewportReportsBySurfaceID[surfaceID] = [
                "phone": TerminalController.MobileViewportReport(
                    columns: 50, rows: 30, updatedAt: date, generation: 20, sticky: true
                )
            ]
        }
        defer {
            for surfaceID in [left, shown] { controller.mobileViewportReportsBySurfaceID[surfaceID] = nil }
            service.debugResetMobileLifecycleStateForTesting()
        }
        service.debugRecordClientIDForTesting("phone", connectionID: old)
        service.debugRecordClientIDForTesting("phone", connectionID: new)

        service.debugRemoveConnectionForTesting(id: old)
        #expect(controller.mobileViewportReportsBySurfaceID[left]?["phone"] == nil)
        #expect(controller.mobileViewportReportsBySurfaceID[shown]?["phone"] != nil)
    }

    /// iPhone networking may stay allowed while policy bans other Macs.
    @MainActor
    @Test func settingsSyncDropsABannedPairedMacWhileIPhoneNetworkingStaysOn() {
        MobileRemoteControlPolicy.overrideForTesting = true
        defer { MobileRemoteControlPolicy.overrideForTesting = nil }
        let registry = MobileHostConnectionRegistry.shared
        let paired = UUID(), phone = UUID()
        for (id, authorization) in [(paired, MobileHostConnectionAuthorizationContext.pairedMac), (phone, .stackBearer)] {
            #expect(registry.insert(idleConnection(id: id), id: id, authorization: authorization, limit: 50))
        }
        defer { registry.remove(id: paired); registry.remove(id: phone) }

        MobileHostService(runtime: PairingRuntime(isNetworkingAllowed: true)).syncToSettings()

        #expect(registry.connection(id: paired) == nil)
        #expect(registry.connection(id: phone) != nil)
    }
}

/// An app whose iPhone networking is on or off; off is the default for dmux.
@MainActor
private final class PairingRuntime: MobileHostPairingRuntime {
    let isNetworkingAllowed: Bool
    init(isNetworkingAllowed: Bool) { self.isNetworkingAllowed = isNetworkingAllowed }
    let listenerState = MobileHostListenerState()
    func configure(auth: AuthCoordinator) {}
    func applyManagedNetworkingPolicy() async {}
    func prepareForStop() {}
    func stopHost() async {}
    func foreground() async {}
    func listenerStateUpdates() -> AsyncStream<MobileHostListenerState> { AsyncStream { $0.finish() } }
}
#endif
