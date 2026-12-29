import CMUXMobileCore
import CmuxAuthRuntime
import CmuxCloud
import CmuxMobileRPC
import CmuxMobileTransport
import CmuxRemoteMac
import CmuxSurfaceCatalogModel
import CryptoKit
import Foundation
import Network
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

extension MobileHostAuthorizationTests {
    /// Fork: what a connection from a paired Mac may do, and when it has to end.
    /// Nested so these never overlap a test that clears the shared connection registry.
    @MainActor
    @Suite(.serialized, .timeLimit(.minutes(1)))
    struct PairedMacConnectionTests {
        /// The requests that the design lists. A copy, so a longer list in the app fails here.
        private static let listed: Set<String> = [
            "mobile.host.status", "mobile.events.probe", "mobile.events.subscribe", "mobile.sync.fetch",
            "mobile.terminal.create", "mobile.terminal.close", "mobile.terminal.rename", "mobile.terminal.input",
            "mobile.terminal.replay", "mobile.terminal.viewport", "mobile.terminal.reattach",
            "mobile.terminal.size_policy.set", "mobile.terminal.participant.disconnect",
            "workspace.create", "workspace.close", "workspace.action",
            "device.workspace.layout", "device.workspace.layout.apply", "device.workspace.terminal.create",
            "notification.feed.list", "notification.feed.mark_read",
        ]

        private let id = MobileHostAuthorizationTests.newMacID()
        private let registry = MobileHostConnectionRegistry()

        /// Serves one connection in memory, as the host does after it let the Mac in.
        private func serve(
            isBanned: @escaping @Sendable () -> Bool = { false },
            handleLayout: @escaping @Sendable (MobileHostRPCRequest) async -> MobileHostRPCResult? = { _ in nil },
            isCurrent: @escaping @Sendable () async -> Bool = { true }
        ) -> (client: PairedMacTestClient, serving: Task<Void, Never>) {
            let ends = MemoryByteTransport.pair()
            let serving = Task { [id, registry] in
                _ = await MobileHostService.acceptTransport(
                    ends.host, authorization: .pairedMac(id), registry: registry, hostDeviceID: "device-1",
                    remoteControlDisabledByPolicy: isBanned, peerRequestHandler: handleLayout, isCurrent: isCurrent
                )
            }
            return (PairedMacTestClient(ends.laptop), serving)
        }

        private func error(
            for method: String, params: [String: Any] = [:],
            authorization: MobileHostConnectionAuthorizationContext, stack: MobileHostRPCResult? = nil
        ) async -> String? {
            let result = await MobileHostService.connectionAuthorizationError(
                for: MobileHostRPCRequest(id: "1", method: method, params: params, auth: nil),
                authorization: authorization, stackAuthorization: { _ in stack }
            )
            guard case let .failure(error) = result else { return nil }
            return error.code
        }

        #if DEBUG // The host's list of methods exists only in debug builds.
        @Test func pairedMacGetsOnlyListedRequests() async {
            #expect(await error(for: "mobile.sync.fetch", authorization: .pairedMac(id)) == nil)
            let others = Set(MobileHostService.irohReleaseGateRPCMethods).subtracting(Self.listed)
            #expect(others.count > 50)
            for method in others.union(["caffeine.set", "made.up", "mobile.rpc.methods"]) {
                #expect(await error(for: method, authorization: .pairedMac(id)) == "method_not_allowed", "\(method)")
            }
            #expect(
                await error(for: "mobile.sync.fetch", params: ["path": "/"], authorization: .pairedMac(id))
                    == "method_not_allowed"
            )
        }
        #endif

        @Test func accountConnectionsStillNeedTheAccountCheck() async {
            let denied = MobileHostRPCResult.failure(MobileHostRPCError(code: "unauthorized", message: ""))
            #expect(await error(for: "workspace.list", authorization: .stackBearer, stack: denied) == "unauthorized")
            #expect(await error(for: "caffeine.set", authorization: .stackBearer) == nil)
            #expect(await error(for: "mobile.host.status", authorization: .stackBearer, stack: denied) == nil)
            // Nobody asks the account about a paired Mac.
            #expect(await error(for: "mobile.sync.fetch", authorization: .pairedMac(id), stack: denied) == nil)
        }

        @Test func ruleRunsBeforeSubscriptionsAndLayoutRequests() async throws {
            let asked = MobileHostConnectionRequestRecorder()
            let (client, serving) = serve(handleLayout: { request in
                guard request.method.hasPrefix("device.workspace.") else { return nil }
                await asked.record(request)
                return .ok(["layout": "here"])
            })

            #expect(try await client.subscribe(to: "browser.frame").errorCode == "method_not_allowed")
            #expect(!MobileHostService.hasEventSubscribers(topic: "browser.frame"))
            let workspace = UUID().uuidString
            let extra = try await client.request("device.workspace.layout", ["workspace_id": workspace, "path": "/"])
            #expect(extra.errorCode == "method_not_allowed")
            #expect(await asked.recordedMethods().isEmpty)

            // The same requests work when they are on the list.
            #expect(try await client.subscribe(to: "workspace.updated").errorCode == nil)
            #expect(try await client.request("device.workspace.layout", ["workspace_id": workspace]).errorCode == nil)
            #expect(await asked.recordedMethods() == ["device.workspace.layout"])

            await client.close()
            await serving.value
            #expect(registry.count == 0)
        }

        /// The layout handler writes its parameters again, which would end the app for this number.
        @Test(arguments: [#"{"n":-1e999}"#, "[-1e999]", "-1e999"])
        func numbersThatJSONCannotWriteAreRefused(layout: String) {
            let request = #"{"id":"1","method":"device.workspace.layout.apply","params":{"layout":\#(layout)}}"#
            guard case .failure(let error) = MobileHostRPCEnvelope.decodeRequest(Data(request.utf8)) else {
                Issue.record("The request was read")
                return
            }
            #expect(error.code == "parse_error")
        }

        /// The list covers only parameters. A ticket could otherwise have what a paired Mac creates added to it.
        @Test func aPairedMacsAccountCredentialsReachNoHandler() async throws {
            let seen = AsyncStream<MobileHostRPCRequest>.makeStream()
            let (client, serving) = serve(handleLayout: { request in
                seen.continuation.yield(request)
                return .ok([:])
            })
            let params = ["workspace_id": UUID().uuidString]
            let auth = ["attach_token": "ticket", "stack_access_token": "account"]
            #expect(try await client.request("device.workspace.layout", params, auth: auth).errorCode == nil)
            var requests = seen.stream.makeAsyncIterator()
            let request = try #require(await requests.next())
            #expect(request.params as? [String: String] == params)
            #expect(request.auth == nil)
            await client.close()
            await serving.value
        }

        /// Also not what runs before the handlers.
        @Test func accountCredentialsAreGoneBeforeTheFirstCheck() async throws {
            let seen = AsyncStream<MobileHostRPCRequest>.makeStream()
            let ends = MemoryByteTransport.pair()
            let connection = MobileHostConnection(
                id: UUID(), transport: ends.host, authorization: .pairedMac(id),
                authorizeRequest: { seen.continuation.yield($0); return nil },
                onAuthorizedRequest: { seen.continuation.yield($0) },
                handleRequest: { seen.continuation.yield($0); return .ok([:]) }, onClose: { _ in }
            )
            let serving = Task { _ = await connection.run() }
            let client = PairedMacTestClient(ends.laptop)
            let reply = try await client.request("mobile.sync.fetch", auth: ["attach_token": "ticket"])
            #expect(reply.errorCode == nil)
            seen.continuation.finish()
            var requests: [MobileHostRPCRequest] = []
            for await request in seen.stream { requests.append(request) }
            #expect(requests.count == 3)
            #expect(requests.allSatisfy { $0.auth == nil })
            await client.close()
            await serving.value
        }

        /// The same message from an account connection does carry them, so the test above tests something.
        @Test func accountCredentialsAreReadFromOtherConnections() {
            let request = MobileHostRPCRequest(
                id: "1", method: "mobile.terminal.create", params: [:],
                auth: MobileHostRPCAuth(attachToken: "ticket", stackAccessToken: "account")
            )
            #expect(request.readable(by: .stackBearer).auth?.attachToken == "ticket")
            #expect(request.readable(by: .pairedMac(id)).auth == nil)
        }

        /// Exact on purpose: the account's status also has push settings, routes and tags.
        @Test func statusTellsAPairedMacOnlyWhatMirroringNeeds() async throws {
            let (client, serving) = serve()
            let status = try await client.request("mobile.host.status").result
            var keys: Set<String> = [
                "mac_device_id", "mac_instance_tag", "terminal_theme_revision_epoch", "capabilities",
            ]
            if MobileHostIdentity.instanceDisplayName() != nil { keys.insert("mac_display_name") }
            #expect(Set(status.keys) == keys)
            #expect(Set(status["capabilities"] as? [String] ?? []) == [
                "events.v1", "notification.feed.v1", "terminal.bytes.v1", "terminal.replay.v1",
                "terminal.input.ordered.v1", "terminal.viewport.v1", "terminal.shared_sizing.v1", "workspace.close.v1",
            ])

            // The mirroring client's own check accepts it.
            let data = try JSONSerialization.data(withJSONObject: status)
            #expect(try MobileHostStatusResponse.decode(data).macDeviceID == "device-1")
            try DeviceLinkHostIdentity.verify(
                statusResponse: data,
                expected: SurfaceDeviceInstanceID(deviceID: "device-1", tag: MobileHostIdentity.instanceTag())
            )
            await client.close()
            await serving.value
        }

        enum End: CaseIterable, Sendable { case removal, policy }

        /// Access ends right after the connection was registered, so whoever ended it may have
        /// looked for connections too early to see this one.
        @Test(arguments: End.allCases)
        func removalDuringAcceptLeavesNoConnection(_ end: End) async {
            let registry = registry
            let isUnregistered: @Sendable () -> Bool = { registry.count == 0 }
            let (client, serving) = serve(
                isBanned: { end == .policy && !isUnregistered() },
                isCurrent: { end == .policy || isUnregistered() }
            )
            #expect(await !client.isAnswered())
            #expect(await client.messagesUntilEnd() == 0)
            await serving.value
            #expect(registry.count == 0)
        }

        /// The other order: the connection is registered, and the removal finds it there.
        @Test func removalAfterRegisteringEndsTheConnection() async {
            let (client, serving) = serve()
            #expect(await client.isAnswered())
            #expect(registry.count == 1)
            let ended = registry.removePairedMacs(id)
            #expect(ended.count == 1)
            for connection in ended { await connection.close(reason: "test") }
            #expect(await client.messagesUntilEnd() == 0)
            await serving.value
            #expect(registry.count == 0)
        }

        /// Even if nothing closes the connection, no request gets through once access has ended.
        @Test(arguments: End.allCases)
        func everyRequestAsksAgain(_ end: End) async throws {
            let asked = MobileHostConnectionRequestRecorder()
            let ended = RemoteMacTestSwitch()
            let (client, serving) = serve(
                isBanned: { end == .policy && ended.isOn },
                handleLayout: { request in
                    await asked.record(request)
                    return .ok([:])
                },
                isCurrent: { end == .policy || !ended.isOn }
            )
            let params = ["workspace_id": UUID().uuidString]
            #expect(try await client.request("device.workspace.layout", params).errorCode == nil)
            ended.turnOn()
            #expect(try await client.request("device.workspace.layout", params).errorCode == "admission_expired")
            #expect(await asked.recordedMethods().count == 1)
            await client.close()
            await serving.value
        }

        @Test func removingPairedMacsLeavesOtherConnections() {
            let other = MobileHostAuthorizationTests.newMacID()
            var ids: [UUID] = []
            for authorization in [MobileHostConnectionAuthorizationContext.pairedMac(id), .pairedMac(id), .pairedMac(other), .stackBearer] {
                let connection = UUID()
                ids.append(connection)
                #expect(registry.insert(
                    MobileHostAuthorizationTests.idleConnection(id: connection),
                    id: connection, authorization: authorization, limit: 10
                ))
            }
            #expect(Set(registry.removePairedMacs(id).map(\.connectionID)) == Set(ids[0...1]))
            #expect(registry.removePairedMacs(id).isEmpty)
            #expect(registry.removePairedMacs(nil).map(\.connectionID) == [ids[2]])
            #expect(registry.snapshot().map(\.connectionID) == [ids[3]])
        }
    }

    nonisolated static func newMacID() -> RemoteMacID {
        RemoteMacID(publicKey: P256.Signing.PrivateKey().publicKey)
    }

    nonisolated static func idleConnection(id: UUID) -> MobileHostConnection {
        MobileHostConnection(
            id: id,
            transport: CmxNetworkByteTransport(acceptedConnection: NWConnection(host: "127.0.0.1", port: 9, using: .tcp)),
            authorizeRequest: { _ in nil }, onAuthorizedRequest: { _ in }, handleRequest: { _ in .ok([:]) }, onClose: { _ in }
        )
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
        for (id, authorization) in [(paired, MobileHostConnectionAuthorizationContext.pairedMac(Self.newMacID())), (phone, .stackBearer)] {
            #expect(registry.insert(Self.idleConnection(id: id), id: id, authorization: authorization, limit: 50))
        }
        defer { registry.remove(id: paired); registry.remove(id: phone) }

        MobileHostService(runtime: PairingRuntime(isNetworkingAllowed: false)).syncToSettings()

        #expect((registry.connection(id: paired) != nil) == !banned)
        #expect(registry.connection(id: phone) == nil)
    }

    /// iPhone networking may stay allowed while policy bans other Macs.
    @MainActor
    @Test func settingsSyncDropsABannedPairedMacWhileIPhoneNetworkingStaysOn() {
        MobileRemoteControlPolicy.overrideForTesting = true
        defer { MobileRemoteControlPolicy.overrideForTesting = nil }
        let registry = MobileHostConnectionRegistry.shared
        let paired = UUID(), phone = UUID()
        for (id, authorization) in [(paired, MobileHostConnectionAuthorizationContext.pairedMac(Self.newMacID())), (phone, .stackBearer)] {
            #expect(registry.insert(Self.idleConnection(id: id), id: id, authorization: authorization, limit: 50))
        }
        defer { registry.remove(id: paired); registry.remove(id: phone) }

        MobileHostService(runtime: PairingRuntime(isNetworkingAllowed: true)).syncToSettings()

        #expect(registry.connection(id: paired) == nil)
        #expect(registry.connection(id: phone) != nil)
    }

    /// The iPhone pairing window and Settings > Mobile show this number, and take it for iPhones.
    @MainActor
    @Test func aPairedMacDoesNotCountAsAPhone() {
        let service = MobileHostService(runtime: PairingRuntime(isNetworkingAllowed: true))
        let registry = MobileHostConnectionRegistry.shared
        let paired = UUID(), phone = UUID()
        defer { registry.remove(id: paired); registry.remove(id: phone) }
        let (phones, all) = (service.statusSnapshot().activeConnectionCount, registry.count)

        #expect(registry.insert(
            Self.idleConnection(id: paired), id: paired, authorization: .pairedMac(Self.newMacID()), limit: all + 1
        ))
        #expect(service.statusSnapshot().activeConnectionCount == phones)
        // It takes a place all the same.
        #expect(!registry.insert(Self.idleConnection(id: phone), id: phone, authorization: .stackBearer, limit: all + 1))

        #expect(registry.insert(Self.idleConnection(id: phone), id: phone, authorization: .stackBearer, limit: all + 2))
        #expect(service.statusSnapshot().activeConnectionCount == phones + 1)
    }

    #if DEBUG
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
    #endif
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
