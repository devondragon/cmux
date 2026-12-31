import AppKit
import CMUXMobileCore
import CmuxCloud
import CmuxMobileRPC
import CmuxMobileTransport
import CmuxRemoteMac
import CmuxSettings
import CmuxSurfaceCatalogModel
import CmuxTerminal
import CryptoKit
import Foundation
import Security
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

extension MobileHostAuthorizationTests {
    /// Fork: a laptop and its hosts in one app, over loopback, with real TLS and real terminals.
    /// Nested because the app's events go to the connections in the shared registry.
    @MainActor
    @Suite(.serialized, .exclusiveAppContext, .timeLimit(.minutes(2)))
    struct RemoteMacHostsTests {
        /// The workspace that the host shares, in a window.
        private let shared = TerminalPortalTestWorkspace()
        private let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false
        )
        private let laptop = RemoteMacTestLaptop()
        private let previousManager = TerminalController.shared.activeTabManagerForCallerNotification()

        init() {
            window.isReleasedWhenClosed = false
            shared.bind(to: window)
            // Where the host opens a new workspace.
            TerminalController.shared.setActiveTabManager(shared.workspace.owningTabManager)
        }

        /// A host that answers like the app. All of them share the app's workspaces.
        ///
        /// - Parameter handling: Answers a request before the app does, or returns nil.
        private func makeHost(
            name: String = "Studio",
            handling: @escaping @Sendable (MobileHostRPCRequest) async -> MobileHostRPCResult? = { _ in nil }
        ) -> RemoteMacTestHost {
            RemoteMacTestHost(
                registry: .shared,
                profile: RemoteMacProfile(name: name, instanceTag: MobileHostIdentity.instanceTag()),
                handleLayout: {
                    if let answer = await handling($0) { return answer }
                    return await MobileHostIrxRuntime.shared.deviceWorkspaceLayouts.handle($0)
                }
            )
        }

        private func start(_ hosts: RemoteMacTestHost...) async {
            await laptop.hosts.start()
            for host in hosts { await host.listen() }
        }

        private func tearDown(_ hosts: RemoteMacTestHost...) async {
            laptop.tearDown()
            for host in hosts { await host.tearDown() }
            TerminalController.shared.setActiveTabManager(previousManager)
            shared.tearDown()
            window.close()
        }

        private func text(of panel: TerminalPanel) -> String {
            panel.surface.readText(region: .screen) ?? ""
        }

        private var sharedPanel: TerminalPanel {
            get throws { try #require(shared.workspace.focusedPanelId.flatMap(shared.workspace.terminalPanel)) }
        }

        /// The host doesn't close a terminal that may be busy, and a shell that is still starting counts as busy.
        private func showPrompt(in terminal: SurfaceResource) throws {
            shared.workspace.updatePanelShellActivityState(
                panelId: try #require(UUID(uuidString: terminal.id.key)), state: .promptIdle
            )
        }

        // MARK: Mirroring

        @Test func mirrorsAWorkspaceWithoutAToken() async throws {
            let host = makeHost()
            await start(host)
            let code = try await host.host.startPairing()
            let id = try await laptop.hosts.pair(
                address: " studio.local:\(host.preferences.port)", code: code.display.lowercased()
            ).id
            #expect(id == host.identity.id)
            await laptop.wait { laptop.entry(id)?.phase == .connected }
            #expect(host.host.laptops.map(\.name) == ["Air"])

            // Open and type. The command itself doesn't contain the word that it prints.
            let source = try sharedPanel
            let mirror = try await laptop.open(shared.workspace, on: host)
            mirror.panel.surface.requestBackgroundSurfaceStartIfNeeded()
            try laptop.type("echo mir''rored\r", into: mirror.panel, of: host)
            await laptop.wait { text(of: source).contains("mirrored") && text(of: mirror.panel).contains("mirrored") }

            // Rename, split, add and close terminals.
            let provider = try #require(laptop.provider(host))
            let terminal = SurfaceResourceID(machine: provider.machine, kind: .terminal, key: source.id.uuidString)
            try await provider.renameTerminal(terminal, name: "build")
            #expect(shared.workspace.panelCustomTitles[source.id] == "build")
            let split = try await provider.createTerminal(nearTabID: source.id.uuidString, splitDirection: .right)
            #expect(shared.workspace.bonsplitController.allPaneIds.count == 2)
            await laptop.wait { laptop.panes(of: host).count == 2 }
            try showPrompt(in: split)
            try await provider.closeTerminal(split.id)
            #expect(Set(shared.workspace.panels.keys) == [source.id])
            await laptop.wait { laptop.panes(of: host).count == 1 }
            let tab = try await provider.createTerminal(
                command: nil, cwd: nil, name: nil, remoteWorkspaceID: shared.id.uuidString
            )
            #expect(shared.workspace.panels.count == 2)
            try showPrompt(in: tab)
            try await provider.closeTerminal(tab.id)

            // Name the workspace, clear the name, and add and close another one.
            try await provider.renameRemoteWorkspace(id: shared.id.uuidString, name: "api server")
            #expect(shared.workspace.customTitle == "api server")
            try await provider.renameRemoteWorkspace(id: shared.id.uuidString, name: "")
            #expect(shared.workspace.customTitle == nil)
            let added = try await provider.createRemoteWorkspace(name: "notes")
            let addedID = try #require(UUID(uuidString: added.id))
            #expect(Workspace.liveWorkspace(id: addedID)?.customTitle == "notes")
            try await provider.closeRemoteWorkspace(id: added.id)
            #expect(Workspace.liveWorkspace(id: addedID) == nil)

            CloudNotificationSyncHub.shared.noteRead(
                notificationIDs: [UUID().uuidString], machineID: provider.machine.rawValue
            )
            await laptop.wait { host.requests.successes(of: "notification.feed.mark_read") == 1 }

            let requests = host.requests.all
            #expect(!requests.contains { $0.hasAuth })
            // Nothing is refused. A replay can come too early, or ask for a terminal that just closed.
            let errors = Set(requests.compactMap(\.errorCode)).subtracting(["viewport_transition", "not_found"])
            #expect(errors.isEmpty, "\(requests.filter { errors.contains($0.errorCode ?? "") }.map(\.method))")
            #expect(host.requests.methods.isSuperset(of: [
                "mobile.host.status", "mobile.events.probe", "mobile.events.subscribe", "mobile.sync.fetch",
                "mobile.terminal.create", "mobile.terminal.close", "mobile.terminal.rename", "mobile.terminal.input",
                "mobile.terminal.replay", "mobile.terminal.viewport", "mobile.terminal.size_policy.set",
                "workspace.create", "workspace.close", "workspace.action", "device.workspace.layout",
                "device.workspace.terminal.create", "notification.feed.list", "notification.feed.mark_read",
            ]))
            await tearDown(host)
        }

        /// What ``mirrorsAWorkspaceWithoutAToken()`` doesn't send, as the app sends it.
        @Test func theHostAllowsLayoutChangesAndDetaching() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let mirror = try await laptop.open(shared.workspace, on: host)
            let provider = try #require(laptop.provider(host))
            _ = try await provider.createTerminal(nearTabID: sharedPanel.id.uuidString, splitDirection: .right)
            await laptop.wait { laptop.panes(of: host).count == 2 && mirror.workspace.bonsplitController.allPaneIds.count == 2 }

            // Move the divider.
            guard case let .split(direction, _, first, second) = mirror.workspace.deviceWorkspaceLayoutSnapshot() else {
                Issue.record("The mirror has no split")
                return await tearDown(host)
            }
            provider.layoutSync.nativeLayoutChanged(
                workspaceID: mirror.workspace.id,
                capturedLayout: .split(direction: direction, ratio: 0.3, first: first, second: second)
            )
            await laptop.wait { host.requests.successes(of: "device.workspace.layout.apply") == 1 }
            guard case let .split(_, ratio, _, _) = shared.workspace.deviceWorkspaceLayoutSnapshot() else {
                Issue.record("The host has no split")
                return await tearDown(host)
            }
            #expect(abs(ratio - 0.3) < 0.05)

            // Disconnect this Mac from the terminal in the size panel, and reattach it.
            let session = try #require(provider.sessions[mirror.panel.id])
            // This Mac takes part in the size once the user uses the terminal here.
            mirror.panel.surface.requestBackgroundSurfaceStartIfNeeded()
            await laptop.wait { mirror.panel.surface.hasLiveSurface }
            try laptop.type(" ", into: mirror.panel, of: host)
            await laptop.wait { session.viewer?.selfParticipantID != nil }
            let participant = try #require(session.viewer?.selfParticipantID)
            #expect(session.sharingDisconnect(participantID: participant, by: nil))
            await laptop.wait { host.requests.successes(of: "mobile.terminal.participant.disconnect") == 1 }
            await laptop.wait { session.viewer?.detachment != nil }
            #expect(session.sharingReattach(asViewer: true))
            await laptop.wait { host.requests.successes(of: "mobile.terminal.reattach") == 1 }
            await laptop.wait { session.viewer?.detachment == nil }

            #expect(!host.requests.all.contains { $0.errorCode == "method_not_allowed" })
            await tearDown(host)
        }

        /// Nobody clicks anything on the laptop while the host goes away and comes back.
        @Test func aLostLinkComesBackByItself() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let mirror = try await laptop.open(shared.workspace, on: host)
            mirror.panel.surface.requestBackgroundSurfaceStartIfNeeded()
            let panes = laptop.panes(of: host)
            let status = try #require(mirror.panel.deviceAttachment)

            await host.host.setAllowsConnections(false)
            await laptop.wait { if case .waiting = laptop.entry(id)?.phase { true } else { false } }
            #expect(!status.isConnected)
            await host.host.setAllowsConnections(true)
            await laptop.wait { laptop.entry(id)?.phase == .connected && status.isConnected }

            #expect(laptop.panes(of: host) == panes)
            #expect(mirror.workspace.terminalPanel(for: mirror.panel.id) === mirror.panel)
            let source = try sharedPanel
            try laptop.type("echo ba''ck\r", into: mirror.panel, of: host)
            await laptop.wait { text(of: source).contains("back") && text(of: mirror.panel).contains("back") }
            await tearDown(host)
        }

        @Test func groupsFollowTheHost() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let workspace = shared.id.uuidString
            await laptop.wait { laptop.entry(id)?.workspaces.contains { $0.id == workspace } == true }
            #expect(laptop.entry(id)?.groups.isEmpty == true)

            // The host sends its workspaces first, so the group is unknown for a moment.
            let manager = try #require(shared.workspace.owningTabManager)
            let group = try #require(manager.createWorkspaceGroup(name: "Website", childWorkspaceIds: [shared.id]))
            await laptop.wait { laptop.entry(id)?.groups[workspace]?.name == "Website" }
            #expect(laptop.entry(id)?.groups[workspace]?.id == group.uuidString)

            // A new name changes only the group.
            let workspaces = laptop.entry(id)?.workspaces
            manager.renameWorkspaceGroup(groupId: group, name: "Shop")
            await laptop.wait { laptop.entry(id)?.groups[workspace]?.name == "Shop" }
            #expect(laptop.entry(id)?.workspaces == workspaces)

            // Taking the group away and bringing it back, as when it comes later than its workspaces.
            let link = try #require(laptop.provider(host)).link
            func send(_ records: [GroupSyncRecord], removing ids: [String] = []) throws {
                let cursor = try #require(link.mirror.groups.cursor)
                link.handle(MobileEventEnvelope(
                    topic: "mobile.sync.delta",
                    payloadJSON: try JSONEncoder().encode(MobileSyncDeltaEvent(
                        epoch: cursor.epoch, collection: .groups, fromRev: cursor.rev, toRev: cursor.rev + 1,
                        records: records, removedIDs: ids
                    )),
                    streamID: nil
                ))
            }
            let record = try #require(link.mirror.groups.orderedRecords.first { $0.id == group.uuidString })
            try send([], removing: [record.id])
            #expect(laptop.entry(id)?.groups.isEmpty == true)
            #expect(laptop.entry(id)?.workspaces.contains { $0.id == workspace } == true)
            try send([record])
            #expect(laptop.entry(id)?.groups[workspace]?.name == "Shop")

            manager.ungroupWorkspaceGroup(groupId: group)
            await laptop.wait { laptop.entry(id)?.groups.isEmpty == true }
            #expect(laptop.entry(id)?.workspaces.contains { $0.id == workspace } == true)
            await tearDown(host)
        }

        @Test func openingNeedsAConnectionAndAWorkspace() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            #expect(laptop.entry(id)?.phase == .idle)
            await #expect(throws: DeviceLinkError.notConnected) {
                try await laptop.hosts.open(workspaceID: shared.id.uuidString, on: id, focus: false)
            }
            await laptop.connect(id)
            await #expect(throws: RemoteMacHosts.Failure.workspaceNotFound) {
                try await laptop.hosts.open(workspaceID: UUID().uuidString, on: id, focus: false)
            }
            await tearDown(host)
        }

        /// Refreshing all machines is what the socket and the Machines panel do.
        @Test func onlyTheUserEndsADisconnect() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let mirror = try await laptop.open(shared.workspace, on: host)

            laptop.hosts.disconnect(id)
            #expect(laptop.entry(id)?.phase == .idle)
            await host.wait { host.host.connected.isEmpty }
            await laptop.catalog.refreshAll(force: true)
            await laptop.catalog.refresh(machine: laptop.machine(host), force: true)
            stagePane(of: laptop.machine(host))
            laptop.hosts.panesWereRestored()
            for _ in 0..<20 { _ = try await laptop.store.pairings() }
            #expect(laptop.entry(id)?.phase == .idle)
            #expect(await laptop.resolver.names.count == 1)
            clearStagedPanes()

            // The Retry button is the user.
            let status = try #require(mirror.panel.deviceAttachment)
            #expect(status.presentation?.showsProgress == false)
            status.retry()
            await laptop.wait { status.isConnected }
            laptop.hosts.disconnect(id)
            await laptop.connect(id)
            #expect(await laptop.resolver.names.count == 3)
            await tearDown(host)
        }

        enum Interruption: CaseIterable, Sendable { case disconnect, remove }

        @Test(arguments: Interruption.allCases)
        func endingADialLeavesNoConnection(_ interruption: Interruption) async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.resolver.hold()
            laptop.hosts.connect(id)
            await laptop.resolver.waitForLookups(1)
            #expect(laptop.entry(id)?.phase == .connecting(attempt: 1))
            try await end(id, by: interruption) { await laptop.resolver.release() }
            #expect(host.requests.all.isEmpty)
            #expect(laptop.provider(host)?.link.isConnected != true)
            await tearDown(host)
        }

        @Test(arguments: Interruption.allCases)
        func endingAKeychainPromptLeavesNoConnection(_ interruption: Interruption) async throws {
            let laptop = RemoteMacTestLaptop(showsKeychainPrompt: true)
            let host = makeHost()
            await start(host)
            await laptop.hosts.start()
            let id = try await laptop.addPairing(with: host)
            laptop.hosts.connect(id)
            for await _ in laptop.keychain.asked { break }
            #expect(laptop.entry(id)?.phase == .connecting(attempt: 1))
            try await end(id, on: laptop, by: interruption) { laptop.keychain.answerPrompt() }
            #expect(laptop.keychain.reads == 1)
            #expect(laptop.provider(host) == nil)
            #expect(host.requests.all.isEmpty)
            laptop.tearDown()
            await tearDown(host)
        }

        /// Disconnects or removes a host, and only then lets go of what the connection waits for.
        private func end(
            _ id: RemoteMacID, on other: RemoteMacTestLaptop? = nil, by interruption: Interruption,
            letGo: () async -> Void
        ) async throws {
            let laptop = other ?? laptop
            switch interruption {
            case .disconnect:
                laptop.hosts.disconnect(id)
                await letGo()
                for _ in 0..<20 { _ = try await laptop.store.pairings() }
                #expect(laptop.entry(id)?.phase == .idle)
            case .remove:
                let removal = Task { try await laptop.hosts.remove(id) }
                await Task.yield()
                await letGo()
                #expect(try await removal.value == .removedOnBoth)
                #expect(laptop.hosts.entries.isEmpty)
            }
        }

        // MARK: Failures

        @Test func retriesOnlyWhatCanSucceed() {
            func failure(_ error: RemoteMacConnectionError) -> DeviceLinkFailure {
                DeviceLinkFailure.classify(error, hostName: "Studio")
            }
            for error in [RemoteMacConnectionError.unavailable, .unreachable, .addressNotAllowed] {
                #expect(failure(error).kind == .transient, "\(error)")
            }
            let final: [(RemoteMacConnectionError, String)] = [
                (.notPaired, "This Mac is no longer paired with Studio. Pair again with File > Connect to Remote dmux Host."),
                (.differentKey, "This isn't the Mac you paired with."),
                (.unsupportedVersion, "The versions of dmux on this Mac and Studio can't talk to each other. Update the older one."),
                (.blockedByPolicy, "Your organization doesn't allow connecting to other Macs."),
            ]
            for (error, message) in final {
                #expect(!failure(error).isRetryable, "\(error)")
                #expect(failure(error).message == message)
            }
            let store: [(PairedMacStoreError, String)] = [
                (.unreadable, "dmux can't read its list of paired Macs."),
                (.notSaved, "dmux couldn't save its list of paired Macs. Check that your disk isn't full, then try again."),
            ]
            for (error, message) in store {
                #expect(DeviceLinkFailure.classify(error, hostName: "Studio").message == message)
            }
            // The account's own links keep their wording.
            let account = DeviceLinkFailure.classify(DeviceLinkError.identityMismatch, hostName: "Studio")
            #expect(account.message.contains("Settings › Devices"))
        }

        @Test func anotherKeyAtTheAddressStopsTheLink() async throws {
            let host = makeHost(), other = makeHost()
            await start(host, other)
            let id = try await laptop.addPairing(with: host)
            try await laptop.hosts.setAddress("studio.local:\(other.preferences.port)", for: id)
            laptop.hosts.connect(id)
            #expect(await laptop.waitUntilBlocked(id)?.message == "This isn't the Mac you paired with.")
            #expect(other.requests.all.isEmpty)

            // The right address is dialed at once.
            await #expect(throws: RemoteMacHosts.Failure.invalidAddress) {
                try await laptop.hosts.setAddress("not an address", for: id)
            }
            try await laptop.hosts.setAddress("mac.local:\(host.preferences.port)", for: id)
            await laptop.wait { laptop.entry(id)?.phase == .connected }
            #expect(await laptop.resolver.names == ["studio.local", "mac.local"])
            #expect(laptop.entry(id)?.host.address.host == "mac.local")
            await tearDown(host, other)
        }

        @Test func changedHostProfileAsksToPairAgain() async throws {
            let host = makeHost()
            await start(host)
            let old = RemoteMacProfile(name: "Studio", instanceTag: "another-tag")
            let id = try await laptop.addPairing(with: host, profile: old)
            laptop.hosts.connect(id)
            let message = try #require(await laptop.waitUntilBlocked(id)).message
            #expect(message == "Your pairing is for another copy of dmux on Studio. To use the one that is running now, pair again with File > Connect to Remote dmux Host.")
            #expect(!host.requests.methods.contains("mobile.events.subscribe"))
            await tearDown(host)
        }

        @Test func aBanWhileConnectedEndsTheLink() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)

            laptop.ban.turnOn()
            laptop.center.post(name: ManagedDevicePolicy.didChangeNotification, object: nil)
            #expect(await laptop.waitUntilBlocked(id)?.message == "Your organization doesn't allow connecting to other Macs.")
            await host.wait { host.host.connected.isEmpty }

            // The list and the Retry button of a pane both come to this.
            for retry in [{ laptop.hosts.connect(id) }, { laptop.provider(host)?.link.refresh() }] {
                retry()
                #expect(laptop.provider(host)?.link.phase == .connecting(attempt: 1))
                #expect(await laptop.waitUntilBlocked(id)?.isRetryable == false)
            }
            #expect(await laptop.resolver.names == ["studio.local"])

            laptop.ban.turnOff()
            await laptop.connect(id)
            await tearDown(host)
        }

        @Test func aLockedKeychainIsReportedAndCanBeRetried() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            laptop.keychain.fail(with: .unavailable(errSecInteractionNotAllowed))
            laptop.hosts.connect(id)
            #expect(laptop.entry(id)?.phase == .connecting(attempt: 1))
            #expect(await laptop.waitUntilBlocked(id)?.isRetryable == false)
            #expect(laptop.entry(id)?.failure?.contains("keychain") == true)
            #expect(await laptop.resolver.names.isEmpty)

            laptop.keychain.fail(with: nil)
            await laptop.connect(id)
            #expect(laptop.entry(id)?.failure == nil)
            await tearDown(host)
        }

        // MARK: Pairing

        @Test func badInputIsRefusedBeforeDialing() async throws {
            await start()
            await #expect(throws: RemoteMacHosts.Failure.invalidAddress) {
                try await laptop.hosts.pair(address: "not an address", code: PairingCode().display)
            }
            await #expect(throws: RemoteMacConnectionError.codeNotAccepted) {
                try await laptop.hosts.pair(address: "studio.local", code: "1234")
            }
            #expect(await laptop.resolver.names.isEmpty)
            #expect(laptop.keychain.reads == 0)
            await tearDown()
        }

        @Test func pairingAgainReplacesTheEntryAndReconnects() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let before = try #require(laptop.entry(id)).host

            let code = try await host.host.startPairing()
            _ = try await laptop.hosts.pair(address: "mac.local:\(host.preferences.port)", code: code.display)

            #expect(laptop.hosts.entries.count == 1)
            let entry = try #require(laptop.entry(id))
            #expect(entry.host.address.host == "mac.local")
            #expect(entry.host.pairedAt > before.pairedAt)
            await laptop.wait { host.requests.successes(of: "mobile.events.subscribe") == 2 }
            await laptop.wait { laptop.entry(id)?.phase == .connected }
            // The old address, the pairing, and the new connection.
            #expect(await laptop.resolver.names == ["studio.local", "mac.local", "mac.local"])
            await tearDown(host)
        }

        /// Both say that they are the same Mac, and both have the same terminals. Only the keys differ.
        @Test func aHostCannotTakeOverAnotherHostsPanes() async throws {
            let host = makeHost(), impostor = makeHost()
            await start(host, impostor)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let mirror = try await laptop.open(shared.workspace, on: host)
            let provider = try #require(laptop.provider(host))

            let code = try await impostor.host.startPairing()
            let other = try await laptop.hosts.pair(
                address: "studio.local:\(impostor.preferences.port)", code: code.display
            ).id
            await laptop.wait { laptop.entry(other)?.phase == .connected && laptop.entry(other)?.workspaces.isEmpty == false }

            #expect(laptop.hosts.entries.map(\.host.profile) == [host.profile, impostor.profile])
            #expect(host.profile == impostor.profile)
            #expect(laptop.provider(host) === provider)
            #expect(laptop.panes(of: host).map(\.panelID) == [mirror.panel.id])
            #expect(laptop.panes(of: impostor).isEmpty)

            // Not even a pane that waits for its host goes to the other one.
            laptop.hosts.disconnect(id)
            let waiting = stagePane(of: laptop.machine(host), showing: try sharedPanel.id)
            await laptop.catalog.refreshAll(force: true)
            #expect(laptop.catalog.machineOwningPanel(waiting) == laptop.machine(host))
            #expect(laptop.panes(of: impostor).isEmpty)
            laptop.catalog.endProjections(panelID: waiting)
            #expect(try await laptop.hosts.remove(other) == .removedOnBoth)
            #expect(laptop.panes(of: host).map(\.panelID) == [mirror.panel.id])
            await tearDown(host, impostor)
        }

        /// A Mac of the account is named by a UUID, which no paired host can be.
        @Test func aHostCannotTakeOverAnAccountsMac() async throws {
            let instance = SurfaceDeviceInstanceID(
                deviceID: UUID().uuidString, tag: MobileHostIdentity.instanceTag()
            )
            #expect(SurfaceMachineID.device(instance).pairedHostID == nil)
            let host = makeHost()
            await start(host)
            let record = DeviceDirectoryRecord(
                instance: instance, deviceName: host.profile.name, platform: "mac", bundleID: nil,
                presenceState: .offline, isPaired: false, lastSeenAt: nil, routes: [], ownerUserID: "test",
                accountTrust: .sameAccount
            )
            let link = DeviceLink(
                record: record,
                runtime: DeviceLinkRuntime(
                    provingTransport: CmxNetworkByteTransportFactory(), routeSelector: DeviceRouteSelector()
                ),
                authorization: RemoteMacLinkAuthorization()
            )
            let account = DeviceSurfaceProvider(record: record, link: link, catalog: laptop.catalog)
            laptop.catalog.register(account)
            let waiting = stagePane(of: account.machine, showing: try sharedPanel.id)

            let code = try await host.host.startPairing()
            let id = try await laptop.hosts.pair(
                address: "studio.local:\(host.preferences.port)", code: code.display
            ).id
            await laptop.wait { laptop.entry(id)?.workspaces.isEmpty == false }
            #expect(laptop.machine(host).pairedHostID == id)
            #expect(laptop.catalog.provider(for: account.machine) === account)
            #expect(laptop.catalog.pendingRestoredProjections.projection(forPanel: waiting) != nil)
            _ = try await laptop.hosts.remove(id)
            #expect(laptop.catalog.provider(for: account.machine) === account)
            #expect(laptop.catalog.pendingRestoredProjections.projection(forPanel: waiting) != nil)

            clearStagedPanes()
            account.stop()
            laptop.catalog.unregister(machine: account.machine)
            await tearDown(host)
        }

        @Test func aPairingThatCannotBeSavedIsUndone() async throws {
            let host = makeHost(), other = makeHost()
            await start(host)
            // The file exists, and nothing can be added to its folder.
            try await laptop.addPairing(with: other)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: laptop.folder.path)
            let code = try await host.host.startPairing()
            await #expect(throws: PairedMacStoreError.notSaved) {
                try await laptop.hosts.pair(address: "studio.local:\(host.preferences.port)", code: code.display)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: laptop.folder.path)
            #expect(try await host.store.pairings().laptops.isEmpty)
            #expect(laptop.hosts.entries.map(\.id) == [other.identity.id])
            await tearDown(host, other)
        }

        enum LateCancel: CaseIterable, Sendable { case hostForgets, hostIsAway, wasPairedBefore }

        /// The host has saved the pairing by the time the user cancels.
        @Test(arguments: LateCancel.allCases)
        func aPairingCanceledWhileTheHostAnswersIsUndone(_ end: LateCancel) async throws {
            let host = PairedHost(
                id: MobileHostAuthorizationTests.newMacID(), profile: RemoteMacProfile(name: "Studio", instanceTag: "tag"),
                address: RemoteMacAddress(host: "studio.local", port: 5000), pairedAt: Date()
            )
            let dialer = RemoteMacTestDialer(host: host, canUnpair: end != .hostIsAway)
            let laptop = RemoteMacTestLaptop(dialer: dialer)
            if end == .wasPairedBefore { try await laptop.store.add(host) }
            await laptop.hosts.start()
            laptop.notices.beginShowing()
            let before = laptop.hosts.entries

            let code = PairingCode().display
            let pairing = Task { try await laptop.hosts.pair(address: "studio.local:5000", code: code) }
            await dialer.waitForPairing()
            pairing.cancel()
            await dialer.answerPairing()
            await #expect(throws: CancellationError.self) { try await pairing.value }
            #expect(laptop.hosts.entries == before)
            #expect(try await laptop.store.pairings().hosts == before.map(\.host))

            guard end != .wasPairedBefore else {
                // The older pairing works on both Macs, so the host isn't asked to forget it.
                for _ in 0..<20 { _ = try await laptop.store.pairings() }
                #expect(await dialer.unpaired.isEmpty)
                #expect(laptop.notices.unread.isEmpty)
                laptop.tearDown()
                return await tearDown()
            }
            // A new pairing waits, or this would end it.
            await dialer.waitForUnpairing()
            await #expect(throws: RemoteMacHosts.Failure.removalInProgress) {
                try await laptop.hosts.pair(address: "studio.local:5000", code: code)
            }
            await dialer.answerUnpairing()
            if end == .hostIsAway {
                await laptop.wait { !laptop.notices.unread.isEmpty }
                #expect(laptop.notices.unread.map(\.text) == [
                    "The pairing was removed on this Mac, but \"Studio\" couldn't be reached and still lists this Mac as paired. Remove this Mac there, too.",
                ])
            } else {
                for _ in 0..<20 { _ = try await laptop.store.pairings() }
                #expect(laptop.notices.unread.isEmpty)
            }
            #expect(await dialer.unpaired == [host.id])

            // Pairing works again.
            let again = Task { try await laptop.hosts.pair(address: "studio.local:5000", code: code) }
            await dialer.waitForPairing()
            await dialer.answerPairing()
            #expect(try await again.value.id == host.id)
            laptop.tearDown()
            await tearDown()
        }

        /// With the real dialer. The host has used up the code when the user cancels, and saves the pairing next.
        @Test(arguments: [true, false])
        func cancelingBeforeTheHostAnswersIsUndone(hostStays: Bool) async throws {
            let host = makeHost()
            await start(host)
            laptop.notices.beginShowing()
            await host.pairingGate.hold()
            let code = try await host.host.startPairing().display
            let pairing = Task {
                try await laptop.hosts.pair(address: "studio.local:\(host.preferences.port)", code: code)
            }
            await host.pairingGate.waitUntilReached()
            pairing.cancel()
            // The laptop waits for the answer. Asking the host to forget it now would be too early.
            for _ in 0..<200 { _ = try await laptop.store.pairings() }
            #expect(laptop.hosts.unsettledPairings == 1)
            #expect(await laptop.resolver.names.count == 1)
            var saved = host.host.paired().makeAsyncIterator()
            if hostStays {
                await host.pairingGate.release()
                // It did save the pairing.
                #expect(await saved.next()?.id == laptop.identity.id)
            } else {
                await host.host.setAllowsConnections(false)
                await host.pairingGate.release()
            }
            await #expect(throws: CancellationError.self) { try await pairing.value }
            await laptop.wait { laptop.hosts.unsettledPairings == 0 }
            #expect(laptop.hosts.entries.isEmpty)
            #expect(try await laptop.store.pairings().hosts.isEmpty)
            #expect(try await host.store.pairings().laptops.isEmpty)
            #expect(laptop.notices.unread.map(\.text) == (hostStays ? [] : [
                "\"studio.local\" may list this Mac as paired. If it does, remove this Mac there.",
            ]))
            await tearDown(host)
        }

        /// However the timing falls, either both Macs list each other in the end or neither does.
        @Test func cancelingAtAnyMomentLeavesBothMacsAgreeing() async throws {
            let host = makeHost()
            await start(host)
            laptop.notices.beginShowing()
            for delay in 0..<25 {
                let code = try await host.host.startPairing().display
                let pairing = Task {
                    try await laptop.hosts.pair(address: "studio.local:\(host.preferences.port)", code: code)
                }
                // The varied timing is the point. Nothing here waits for a state.
                try await Task.sleep(for: .milliseconds(delay))
                pairing.cancel()
                let isPaired = (try? await pairing.value) != nil
                await laptop.wait { laptop.hosts.unsettledPairings == 0 }
                #expect(try await laptop.store.pairings().hosts.isEmpty == !isPaired, "after \(delay) ms")
                #expect(try await host.store.pairings().laptops.isEmpty == !isPaired, "after \(delay) ms")
                if isPaired { #expect(try await laptop.hosts.remove(host.identity.id) == .removedOnBoth) }
            }
            #expect(laptop.notices.unread.isEmpty)
            await tearDown(host)
        }

        /// The dial of the first attempt ends just as the user cancels it. Its host may have saved the pairing
        /// by then, and undoing that would end the pairing of a second attempt.
        @Test func aSecondAttemptWaitsForACanceledOneThatHasDialed() async throws {
            let host = PairedHost(
                id: MobileHostAuthorizationTests.newMacID(), profile: RemoteMacProfile(name: "Studio", instanceTag: "tag"),
                address: RemoteMacAddress(host: "studio.local", port: 5000), pairedAt: Date()
            )
            let dialer = RemoteMacTestDialer(host: host, answersAtOnce: true, canUnpair: true)
            let laptop = RemoteMacTestLaptop(dialer: dialer)
            await laptop.hosts.start()
            await dialer.dialGate.hold()
            let first = Task { try await laptop.hosts.pair(address: "studio.local:5000", code: PairingCode().display) }
            await dialer.dialGate.waitUntilReached()
            first.cancel()
            // Only the first dial is held up.
            await dialer.letLaterDialsThrough()

            await #expect(throws: RemoteMacHosts.Failure.removalInProgress) {
                try await laptop.hosts.pair(address: "studio.local:5000", code: PairingCode().display)
            }
            await dialer.dialGate.release()
            await #expect(throws: CancellationError.self) { try await first.value }
            await dialer.waitForUnpairing()
            await dialer.answerUnpairing()
            await laptop.wait { laptop.hosts.unsettledPairings == 0 }
            #expect(await dialer.unpaired == [host.id])
            #expect(try await laptop.store.pairings().hosts.isEmpty)

            let next = try await laptop.hosts.pair(address: "studio.local:5000", code: PairingCode().display)
            #expect(try await laptop.store.pairings().hosts.map(\.id) == [next.id])
            #expect(laptop.hosts.unsettledPairings == 0)
            laptop.tearDown()
            await tearDown()
        }

        /// The first attempt waits for as long as the prompt is open, and hasn't reached a host.
        @Test func anAttemptCanceledDuringAKeychainPromptDoesNotBlockTheNext() async throws {
            let host = PairedHost(
                id: MobileHostAuthorizationTests.newMacID(), profile: RemoteMacProfile(name: "Studio", instanceTag: "tag"),
                address: RemoteMacAddress(host: "studio.local", port: 5000), pairedAt: Date()
            )
            let dialer = RemoteMacTestDialer(host: host, answersAtOnce: true, canUnpair: true)
            let laptop = RemoteMacTestLaptop(showsKeychainPrompt: true, dialer: dialer)
            await laptop.hosts.start()
            let first = Task { try await laptop.hosts.pair(address: "studio.local:5000", code: PairingCode().display) }
            for await _ in laptop.keychain.asked { break }
            first.cancel()
            let second = Task { try await laptop.hosts.pair(address: "studio.local:5000", code: PairingCode().display) }
            for _ in 0..<20 { _ = try await laptop.store.pairings() }
            laptop.keychain.answerPrompt()
            #expect(try await second.value.id == host.id)
            await #expect(throws: CancellationError.self) { try await first.value }
            #expect(await dialer.unpaired.isEmpty)
            #expect(laptop.hosts.unsettledPairings == 0)
            laptop.tearDown()
            await tearDown()
        }

        /// Both have passed the first check by the time the prompt is answered.
        @Test func onlyOneOfTwoAttemptsBehindAKeychainPromptDials() async throws {
            let host = PairedHost(
                id: MobileHostAuthorizationTests.newMacID(), profile: RemoteMacProfile(name: "Studio", instanceTag: "tag"),
                address: RemoteMacAddress(host: "studio.local", port: 5000), pairedAt: Date()
            )
            let dialer = RemoteMacTestDialer(host: host, answersAtOnce: true, canUnpair: true)
            let laptop = RemoteMacTestLaptop(showsKeychainPrompt: true, dialer: dialer)
            await laptop.hosts.start()
            await dialer.dialGate.hold()
            let attempts = (0..<2).map { _ in
                Task { try await laptop.hosts.pair(address: "studio.local:5000", code: PairingCode().display) }
            }
            for await _ in laptop.keychain.asked { break }
            for _ in 0..<20 { _ = try await laptop.store.pairings() }
            laptop.keychain.answerPrompt()
            await dialer.dialGate.waitUntilReached()
            for _ in 0..<20 { _ = try await laptop.store.pairings() }
            await dialer.dialGate.release()

            var paired: [RemoteMacID] = [], failures: [RemoteMacHosts.Failure] = []
            for attempt in attempts {
                do { paired.append(try await attempt.value.id) } catch { failures.append(try #require(error as? RemoteMacHosts.Failure)) }
            }
            #expect(paired == [host.id])
            #expect(failures == [.removalInProgress])
            #expect(await dialer.dials == 1)
            #expect(await dialer.unpaired.isEmpty)
            laptop.tearDown()
            await tearDown()
        }

        /// A keychain prompt can be open for hours before the dial. A removal in that time is over by then.
        @Test func aRemovalThatEndedBeforeTheDialKeepsTheNewPairing() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            let code = try await host.host.startPairing().display
            await laptop.nameGate.hold()
            let pairing = Task {
                try await laptop.hosts.pair(address: "studio.local:\(host.preferences.port)", code: code)
            }
            await laptop.nameGate.waitUntilReached()
            #expect(try await laptop.hosts.remove(id) == .removedOnBoth)
            await laptop.nameGate.release()

            #expect(try await pairing.value.id == id)
            #expect(try await laptop.store.pairings().hosts.map(\.id) == [id])
            #expect(try await host.store.pairings().laptops.map(\.id) == [laptop.identity.id])
            await tearDown(host)
        }

        /// A dial that fails leaves nothing to settle.
        @Test func aFailedDialDoesNotBlockTheNextAttempt() async throws {
            let host = makeHost()
            await start(host)
            await #expect(throws: RemoteMacConnectionError.unreachable) {
                try await laptop.hosts.pair(address: "studio.local:1", code: PairingCode().display)
            }
            #expect(laptop.hosts.unsettledPairings == 0)
            let code = try await host.host.startPairing().display
            _ = try await laptop.hosts.pair(address: "studio.local:\(host.preferences.port)", code: code)
            await tearDown(host)
        }

        /// The connection ends after the message was sent, so the host may have saved this Mac.
        @Test(arguments: [true, false], [true, false])
        func aLostAnswerIsUndone(isCanceled: Bool, canUnpair: Bool) async throws {
            let host = PairedHost(
                id: MobileHostAuthorizationTests.newMacID(), profile: RemoteMacProfile(name: "Studio", instanceTag: "tag"),
                address: RemoteMacAddress(host: "studio.local", port: 5000), pairedAt: Date()
            )
            let dialer = RemoteMacTestDialer(host: host, answersPairing: false, canUnpair: canUnpair)
            let laptop = RemoteMacTestLaptop(dialer: dialer)
            await laptop.hosts.start()
            laptop.notices.beginShowing()
            let pairing = Task { try await laptop.hosts.pair(address: "studio.local:5000", code: PairingCode().display) }
            await dialer.waitForPairing()
            if isCanceled { pairing.cancel() }
            await dialer.answerPairing()
            // The user doesn't wait for the rest.
            if isCanceled {
                await #expect(throws: CancellationError.self) { try await pairing.value }
            } else {
                await #expect(throws: RemoteMacConnectionError.unreachable) { try await pairing.value }
            }
            #expect(laptop.hosts.unsettledPairings == 1)
            await dialer.waitForUnpairing()
            await dialer.answerUnpairing()
            await laptop.wait { laptop.hosts.unsettledPairings == 0 }
            #expect(await dialer.unpaired == [host.id])
            // Without an answer, nobody here knows whether the host saved this Mac.
            #expect(laptop.notices.unread.map(\.text) == (canUnpair ? [] : [
                "\"studio.local\" may list this Mac as paired. If it does, remove this Mac there.",
            ]))
            #expect(laptop.hosts.entries.isEmpty)
            laptop.tearDown()
            await tearDown()
        }

        /// The second one could otherwise end a pairing that is made right after the first.
        @Test func twoRemovalsOfOneHostDoNotOverlap() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.resolver.hold()
            let first = Task { try await laptop.hosts.remove(id) }
            await laptop.resolver.waitForLookups(1)
            let second = Task { try await laptop.hosts.remove(id) }
            #expect(try await second.value == .alreadyRunning)
            await laptop.resolver.release()
            #expect(try await first.value == .removedOnBoth)
            #expect(await laptop.resolver.names.count == 1)

            let code = try await host.host.startPairing()
            _ = try await laptop.hosts.pair(address: "studio.local:\(host.preferences.port)", code: code.display)
            await laptop.wait { laptop.entry(id)?.phase == .connected }
            #expect(try await host.store.pairings().laptops.map(\.id) == [laptop.identity.id])
            await tearDown(host)
        }

        /// "Remove this Mac there, too" would make the user remove the new pairing.
        @Test func pairingAgainDropsWhatWasSaidAboutTheHost() async throws {
            let host = makeHost(), other = makeHost(name: "Mini")
            await start(host, other)
            let id = try await laptop.addPairing(with: host), otherID = try await laptop.addPairing(with: other)
            laptop.notices.beginShowing()
            await host.host.setAllowsConnections(false)
            await other.host.setAllowsConnections(false)
            _ = try await laptop.hosts.remove(id)
            _ = try await laptop.hosts.remove(otherID)
            #expect(laptop.notices.unread.map(\.subject) == [.host(id), .host(otherID)])

            await host.listenOnAFreePort()
            let code = try await host.host.startPairing()
            _ = try await laptop.hosts.pair(address: "studio.local:\(host.preferences.port)", code: code.display)
            #expect(laptop.notices.unread.map(\.subject) == [.host(otherID)])
            await tearDown(host, other)
        }

        /// The other direction would leave the host without a pairing that the laptop still has.
        @Test func aFailedSaveKeepsAnOlderPairing() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let before = try #require(laptop.entry(id)).host
            let code = try await host.host.startPairing()
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: laptop.folder.path)
            await #expect(throws: PairedMacStoreError.notSaved) {
                try await laptop.hosts.pair(address: "mac.local:\(host.preferences.port)", code: code.display)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: laptop.folder.path)

            #expect(try await host.store.pairings().laptops.map(\.id) == [laptop.identity.id])
            #expect(laptop.hosts.entries.map(\.host) == [before])
            laptop.hosts.disconnect(id)
            await laptop.connect(id)
            #expect(await laptop.resolver.names.last == "studio.local")
            await tearDown(host)
        }

        @Test func pairingWaitsForARemoval() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            let address = "studio.local:\(host.preferences.port)"
            let code = try await host.host.startPairing().display

            // While a removal runs, the code isn't even used.
            await laptop.resolver.hold()
            let removal = Task { try await laptop.hosts.remove(id) }
            await laptop.resolver.waitForLookups(1)
            await #expect(throws: RemoteMacHosts.Failure.removalInProgress) {
                try await laptop.hosts.pair(address: address, code: code)
            }
            await laptop.resolver.release()
            #expect(try await removal.value == .removedOnBoth)
            _ = try await laptop.hosts.pair(address: address, code: code)
            await laptop.wait { laptop.entry(id)?.phase == .connected }

            // A removal that starts while this Mac pairs again wins too.
            let again = try await host.host.startPairing().display
            let lookups = await laptop.resolver.names.count
            await laptop.resolver.hold()
            let pairing = Task { try await laptop.hosts.pair(address: address, code: again) }
            await laptop.resolver.waitForLookups(lookups + 1)
            let late = Task { try await laptop.hosts.remove(id) }
            await laptop.resolver.waitForLookups(lookups + 2)
            await laptop.resolver.release()
            await #expect(throws: RemoteMacHosts.Failure.removalInProgress) { try await pairing.value }
            _ = try await late.value
            #expect(laptop.hosts.entries.isEmpty)
            #expect(try await laptop.store.pairings().hosts.isEmpty)
            #expect(try await host.store.pairings().laptops.isEmpty)
            await tearDown(host)
        }

        @Test func anUnreadableFileIsReported() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            #expect(!laptop.hosts.pairingsAreUnreadable)
            let file = laptop.folder.appendingPathComponent("pairings.json")
            let good = try Data(contentsOf: file)
            try Data("damaged".utf8).write(to: file)
            await #expect(throws: PairedMacStoreError.unreadable) {
                try await laptop.hosts.pair(address: "studio.local", code: PairingCode().display)
            }
            #expect(laptop.hosts.pairingsAreUnreadable)
            #expect(laptop.hosts.entries.map(\.id) == [id])
            laptop.hosts.connect(id)
            #expect(await laptop.waitUntilBlocked(id)?.message.contains("list of paired Macs") == true)
            #expect(await laptop.resolver.names.isEmpty)

            // The removal counts right away, and also once the file is back.
            await #expect(throws: PairedMacStoreError.unreadable) { try await laptop.hosts.remove(id) }
            #expect(laptop.hosts.entries.isEmpty)
            try good.write(to: file)
            await laptop.restart()
            #expect(!laptop.hosts.pairingsAreUnreadable)
            #expect(laptop.hosts.entries.isEmpty)
            await tearDown(host)
        }

        // MARK: Removal

        @Test func hostRemovalKeepsPanesAndSaysSo() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let mirror = try await laptop.open(shared.workspace, on: host)
            mirror.panel.surface.requestBackgroundSurfaceStartIfNeeded()
            try laptop.type("echo last''line\r", into: mirror.panel, of: host)
            await laptop.wait { text(of: mirror.panel).contains("lastline") }

            try await host.host.remove(laptop.identity.id)

            #expect(await laptop.waitUntilBlocked(id)?.isRetryable == false)
            let failure = try #require(laptop.entry(id)?.failure)
            #expect(failure.contains("This Mac is no longer paired with Studio."))
            #expect(Workspace.liveWorkspace(id: mirror.workspace.id)?.panels[mirror.panel.id] != nil)
            #expect(text(of: mirror.panel).contains("lastline"))
            #expect(mirror.panel.deviceAttachment?.presentation?.detail == failure)
            #expect(mirror.panel.deviceAttachment?.presentation?.showsProgress == false)

            // Pairing again fills the same pane.
            let code = try await host.host.startPairing()
            _ = try await laptop.hosts.pair(address: "studio.local:\(host.preferences.port)", code: code.display)
            await laptop.wait { mirror.panel.deviceAttachment?.isConnected == true }
            #expect(laptop.panes(of: host).map(\.panelID) == [mirror.panel.id])
            #expect(mirror.panel.deviceAttachment?.presentation == nil)
            #expect(mirror.panel.deviceAttachment?.blockedReason == nil)
            try laptop.type("echo next''line\r", into: mirror.panel, of: host)
            await laptop.wait { text(of: mirror.panel).contains("nextline") }
            await tearDown(host)
        }

        @Test func laptopRemovalClosesPanesHereOnly() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let alone = try await laptop.open(shared.workspace, on: host)
            // A workspace of this Mac with one mirrored pane next to its own.
            let manager = try #require(alone.workspace.owningTabManager)
            let mixed = try #require(manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false))
            let local = try #require(mixed.focusedPanelId)
            let mirrored = try #require(laptop.panes(of: host).first).resource
            _ = try await laptop.catalog.project(
                mirrored, into: .workspace(id: mixed.id, placement: .split), focus: false, reuseExisting: false
            )
            #expect(mixed.panels.count == 2)
            #expect(laptop.panes(of: host).count == 2)
            // A split that waits for the host to make its terminal.
            let reserved = try #require(mixed.reserveCloudTerminalPane(
                machine: laptop.machine(host), at: .workspace(id: mixed.id, placement: .split), focus: false
            ))
            #expect(mixed.panels[reserved.panelID] != nil)
            let link = try #require(laptop.provider(host)).link

            var phaseWhileClosing: DeviceLink.Phase?
            withObservationTracking { _ = laptop.catalog.projections } onChange: {
                MainActor.assumeIsolated { phaseWhileClosing = link.phase }
            }
            #expect(try await laptop.hosts.remove(id) == .removedOnBoth)

            // The link ended before the first pane closed.
            #expect(phaseWhileClosing == .idle)
            #expect(laptop.panes(of: host).isEmpty)
            #expect(Workspace.liveWorkspace(id: alone.workspace.id) == nil)
            #expect(Workspace.liveWorkspace(id: mixed.id) != nil)
            #expect(Set(mixed.panels.keys) == [local])
            #expect(mixed.cloudPendingCreations.isEmpty)
            #expect(laptop.provider(host) == nil)
            #expect(laptop.hosts.entries.isEmpty)
            #expect(try await laptop.store.pairings().hosts.isEmpty)

            await host.wait { host.host.connected.isEmpty && host.host.laptops.isEmpty }
            #expect(shared.workspace.panels.count == 1)
            #expect(host.requests.methods.isDisjoint(with: ["mobile.terminal.close", "workspace.close"]))
            manager.closeWorkspace(mixed, recordHistory: false)
            await tearDown(host)
        }

        @Test func removalWhenTheHostIsAway() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await host.host.setAllowsConnections(false)

            #expect(try await laptop.hosts.remove(id) == .hostStillListsThisMac)

            #expect(laptop.hosts.entries.isEmpty)
            #expect(try await laptop.store.pairings().hosts.isEmpty)
            #expect(try await host.store.pairings().laptops.map(\.id) == [laptop.identity.id])
            // Nothing is left to connect to.
            laptop.hosts.connect(id)
            #expect(laptop.hosts.entries.isEmpty)
            await tearDown(host)
        }

        /// A window doesn't stay empty, and doesn't get a workspace that nobody asked for.
        @Test func removalClosesAWindowWithNothingElse() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            await laptop.wait { laptop.entry(id)?.workspaces.isEmpty == false }
            let other = TerminalPortalTestWorkspace()
            let otherWindow = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .closable],
                backing: .buffered, defer: false
            )
            otherWindow.isReleasedWhenClosed = false
            other.bind(to: otherWindow)
            let workspace = other.workspace
            let local = try #require(workspace.focusedPanelId)
            _ = try await laptop.catalog.project(
                SurfaceResourceID(machine: laptop.machine(host), kind: .terminal, key: try sharedPanel.id.uuidString),
                into: .workspace(id: workspace.id, placement: .split), focus: false, reuseExisting: false
            )
            _ = workspace.closePanel(local, force: true)
            #expect(Set(workspace.panels.keys) == Set(laptop.panes(of: host).map(\.panelID)))

            #expect(try await laptop.hosts.remove(id) == .removedOnBoth)

            #expect(Workspace.liveWorkspace(id: workspace.id) == nil)
            #expect(!otherWindow.isVisible)
            #expect(Workspace.liveWorkspace(id: shared.id)?.panels.count == 1)
            #expect(host.requests.methods.isDisjoint(with: ["mobile.terminal.close", "workspace.close"]))
            other.tearDown()
            otherWindow.close()
            await tearDown(host)
        }

        // MARK: After a restart

        @Test func restoredPanesConnectTheirHost() async throws {
            let first = makeHost(name: "First"), second = makeHost(name: "Second")
            await start(first, second)
            let id = try await laptop.addPairing(with: first, at: "first.local")
            let other = try await laptop.addPairing(with: second, at: "second.local")

            // Without panes there is nothing to do.
            laptop.hosts.connectRestoredHosts()
            #expect(laptop.hosts.entries.map(\.phase) == [.idle, .idle])

            stagePane(of: laptop.machine(first))
            // A Mac that isn't paired has panes too.
            stagePane(of: unpairedMachine)
            stagePane(of: .device(SurfaceDeviceInstanceID(deviceID: UUID().uuidString, tag: "default")))
            laptop.hosts.connectRestoredHosts()
            await laptop.wait { laptop.entry(id)?.phase == .connected }
            #expect(await laptop.resolver.names == ["first.local"])
            #expect(laptop.entry(other)?.phase == .idle)
            #expect(second.requests.all.isEmpty)
            clearStagedPanes()
            await tearDown(first, second)
        }

        @Test func withoutRestoredPanesNothingIsRead() async throws {
            laptop.hosts.connectRestoredHosts()
            #expect(laptop.keychain.reads == 0)
            // With panes but without pairings, there is still no reason to ask for the key.
            stagePane(of: unpairedMachine)
            await start()
            laptop.hosts.connectRestoredHosts()
            for _ in 0..<20 { _ = try await laptop.store.pairings() }
            #expect(laptop.keychain.reads == 0)
            #expect(!FileManager.default.fileExists(atPath: laptop.folder.path))
            clearStagedPanes()
            await tearDown()
        }

        private var unpairedMachine: SurfaceMachineID {
            .device(SurfaceDeviceInstanceID(deviceID: MobileHostAuthorizationTests.newMacID().hex, tag: "default"))
        }

        /// Records a pane that waits for its Mac. It has no panel, so only the catalog knows it.
        @discardableResult
        private func stagePane(of machine: SurfaceMachineID, showing terminal: UUID = UUID()) -> UUID {
            let panel = UUID()
            laptop.catalog.pendingRestoredProjections.stage(
                SurfaceProjectionRecord(
                    panelID: panel, resource: SurfaceResourceID(machine: machine, kind: .terminal, key: terminal.uuidString)
                ),
                workspaceID: shared.id
            )
            return panel
        }

        private func clearStagedPanes() {
            laptop.catalog.pendingRestoredProjections = SurfaceProjectionRestoreStore()
        }

        enum Route: CaseIterable, Sendable { case lastSession, history, savedGroup }

        /// Mirrors the shared workspace, closes the mirror, starts over, and brings the mirror back.
        ///
        /// - Parameter prepare: Runs after the restart, before the mirror comes back.
        /// - Returns: The restored workspace, and what its only pane says.
        private func restoreMirror(
            of host: RemoteMacTestHost, by route: Route = .lastSession, after prepare: () async throws -> Void = {}
        ) async throws -> (workspace: Workspace, status: DeviceTerminalAttachmentStatus) {
            await laptop.connect(host.identity.id)
            let mirror = try await laptop.open(shared.workspace, on: host).workspace
            let snapshot = mirror.sessionSnapshot(includeScrollback: false)
            #expect(snapshot.surfaceProjections?.map(\.resource.machine) == [laptop.machine(host)])
            let manager = try #require(mirror.owningTabManager)
            manager.closeWorkspace(mirror, recordHistory: route == .history)
            await laptop.restart()
            try await prepare()

            switch route {
            case .lastSession:
                try #require(manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false)).restoreSessionSnapshot(snapshot)
            case .history:
                #expect(AppDelegate.shared?.reopenMostRecentlyClosedItem(
                    preferredTabManager: manager, shouldActivate: false
                ) == true)
            case .savedGroup:
                #expect(manager.restoreSavedGroup(
                    SessionWorkspaceGroupSnapshot(id: UUID(), name: "Saved", isCollapsed: false),
                    workspaces: [snapshot], selecting: nil, excludingStableIdentities: [], excludingWorkspaceIds: []
                ) == [0])
            }
            let pane = try #require(laptop.catalog.pendingRestoredProjections.projections.first)
            #expect(pane.resource.machine == laptop.machine(host))
            let restored = try #require(Workspace.liveWorkspace(id: pane.workspaceID))
            return (restored, try #require(restored.terminalPanel(for: pane.panelID)?.deviceAttachment))
        }

        private func waitUntilFilled(_ workspace: Workspace, from host: RemoteMacTestHost) async {
            await laptop.wait {
                laptop.panes(of: host).contains {
                    $0.workspaceID == workspace.id
                        && workspace.terminalPanel(for: $0.panelID)?.deviceAttachment?.isConnected == true
                }
            }
            #expect(workspace.panels.count == 1)
        }

        private func close(_ workspace: Workspace) {
            workspace.owningTabManager?.closeWorkspace(workspace, recordHistory: false)
        }

        @Test(arguments: Route.allCases)
        func aRestoredPaneFillsIn(_ route: Route) async throws {
            let host = makeHost()
            await start(host)
            try await laptop.addPairing(with: host)
            // Nobody tells the hosts to look. The catalog does.
            let restored = try await restoreMirror(of: host, by: route)
            await waitUntilFilled(restored.workspace, from: host)
            close(restored.workspace)
            await tearDown(host)
        }

        @Test func aRestoredPaneSaysThatTheHostRemovedThisMac() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            let restored = try await restoreMirror(of: host) { try await host.host.remove(laptop.identity.id) }
            _ = await laptop.waitUntilBlocked(id)
            #expect(restored.status.presentation?.detail == laptop.entry(id)?.failure)

            // Retry reaches the link, and doesn't show progress forever.
            let lookups = await laptop.resolver.names.count
            restored.status.retry()
            #expect(restored.status.isConnecting)
            await laptop.wait { !restored.status.isConnecting }
            #expect(await laptop.resolver.names.count == lookups + 1)
            #expect(restored.status.presentation?.detail == laptop.entry(id)?.failure)
            close(restored.workspace)
            await tearDown(host)
        }

        @Test func aRestoredPaneSaysThatTheKeyIsLocked() async throws {
            let host = makeHost()
            await start(host)
            try await laptop.addPairing(with: host)
            let restored = try await restoreMirror(of: host) {
                laptop.keychain.fail(with: .unavailable(errSecInteractionNotAllowed))
            }
            await laptop.wait { restored.status.blockedReason?.contains("keychain") == true }
            #expect(restored.status.presentation?.showsProgress == false)
            // Another restored pane doesn't bring up another prompt.
            let reads = laptop.keychain.reads
            laptop.hosts.panesWereRestored()
            for _ in 0..<20 { _ = try await laptop.store.pairings() }
            #expect(laptop.keychain.reads == reads)

            laptop.keychain.fail(with: nil)
            restored.status.retry()
            await waitUntilFilled(restored.workspace, from: host)
            close(restored.workspace)
            await tearDown(host)
        }

        @Test(arguments: [Route.history, .savedGroup])
        func aRestoredPaneSaysThatItsHostIsNotPaired(_ route: Route) async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            let restored = try await restoreMirror(of: host, by: route) { _ = try await laptop.hosts.remove(id) }
            await laptop.wait { restored.status.blockedReason != nil }
            #expect(restored.status.presentation?.detail.contains("no longer paired") == true)

            restored.status.retry()
            #expect(restored.status.isConnecting)
            await laptop.wait { !restored.status.isConnecting }
            #expect(restored.status.presentation?.detail.contains("no longer paired") == true)

            // The pane fills in once the Macs are paired again.
            let code = try await host.host.startPairing()
            _ = try await laptop.hosts.pair(address: "studio.local:\(host.preferences.port)", code: code.display)
            await waitUntilFilled(restored.workspace, from: host)
            close(restored.workspace)
            await tearDown(host)
        }

        /// A single closed tab comes back as a pane of its Mac, and not as a shell of this one.
        @Test func aReopenedTabWaitsForItsHost() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let manager = try #require(shared.workspace.owningTabManager)
            let mixed = try #require(manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false))
            await laptop.wait { laptop.entry(id)?.workspaces.isEmpty == false }
            _ = try await laptop.catalog.project(
                SurfaceResourceID(machine: laptop.machine(host), kind: .terminal, key: try sharedPanel.id.uuidString),
                into: .workspace(id: mixed.id, placement: .tab), focus: false, reuseExisting: false
            )
            #expect(try await laptop.hosts.remove(id) == .removedOnBoth)
            #expect(mixed.panels.count == 1)

            #expect(AppDelegate.shared?.reopenMostRecentlyClosedItem(
                preferredTabManager: manager, shouldActivate: false
            ) == true)
            #expect(mixed.panels.count == 2)
            let pane = try #require(laptop.catalog.pendingRestoredProjections.projections.first)
            let status = try #require(mixed.terminalPanel(for: pane.panelID)?.deviceAttachment)
            await laptop.wait { status.blockedReason?.contains("no longer paired") == true }
            close(mixed)
            await tearDown(host)
        }

        /// Closing a tab of a mirrored workspace closes the terminal on the host too.
        @Test func aReopenedTabSaysThatItsTerminalIsClosed() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let pane = try #require(shared.workspace.bonsplitController.allPaneIds.first)
            let second = try #require(shared.workspace.newTerminalSurface(inPane: pane, focus: false))
            shared.workspace.updatePanelShellActivityState(panelId: second.id, state: .promptIdle)
            await laptop.wait { laptop.catalog.resources[resource(second.id, on: host)] != nil }
            let mirror = try await laptop.open(shared.workspace, on: host).workspace
            await laptop.wait { laptop.panes(of: host).count == 2 }
            await laptop.provider(host)?.layoutSync.waitForIdle()

            let closing = try #require(laptop.panes(of: host).first { $0.resource.key == second.id.uuidString }).panelID
            let entry = try closedTab(closing, in: mirror)
            #expect(mirror.closePanel(closing, force: true))
            await laptop.wait { laptop.catalog.resources[resource(second.id, on: host)] == nil }
            #expect(shared.workspace.panels[second.id] == nil)

            let reopened = try #require(mirror.restoreClosedPanel(entry))
            let status = try #require(mirror.terminalPanel(for: reopened)?.deviceAttachment)
            await laptop.wait { status.isTerminalClosed }
            #expect(status.presentation?.title == "Terminal closed")
            #expect(status.presentation?.detail == "This terminal is no longer open on the other Mac.")
            #expect(status.presentation?.showsReconnectButton == false)
            #expect(laptop.entry(id)?.phase == .connected)

            // Whoever retries anyway gets the same answer.
            status.retry()
            #expect(status.isConnecting)
            await laptop.wait { !status.isConnecting }
            #expect(status.isTerminalClosed)

            // Without a connection nobody knows, so the pane says only that.
            laptop.hosts.disconnect(id)
            #expect(!status.isTerminalClosed)
            #expect(status.presentation?.title == "Mac disconnected")
            close(mirror)
            await tearDown(host)
        }

        private func resource(_ terminal: UUID, on host: RemoteMacTestHost) -> SurfaceResourceID {
            SurfaceResourceID(machine: laptop.machine(host), kind: .terminal, key: terminal.uuidString)
        }

        // MARK: The end of the progress

        /// Every state of a link with every state of its list.
        @Test func onlyALinkOnItsWayShowsProgress() {
            let failure = DeviceLinkFailure(kind: .identity, code: "test", message: "No.")
            var expected: [(DeviceLink.Phase, DeviceLink.TerminalList, Bool, DeviceWaitingPaneNotice)] = [
                (.connected, .pending, false, .connecting), (.connected, .pending, true, .connecting),
                (.connected, .failed, false, .disconnected), (.connected, .failed, true, .disconnected),
                (.connected, .current, false, .terminalClosed), (.connected, .current, true, .disconnected),
            ]
            // Without a connection, the list from the last one changes nothing.
            for list in [DeviceLink.TerminalList.pending, .current, .failed] {
                for isListed in [true, false] {
                    expected.append((.idle, list, isListed, .disconnected))
                    expected.append((.connecting(attempt: 1), list, isListed, .connecting))
                    expected.append((.waiting(attempt: 1, delay: .seconds(1)), list, isListed, .disconnected))
                    expected.append((.blocked(failure), list, isListed, .blocked("No.")))
                }
            }
            let notices = [DeviceWaitingPaneNotice.connecting, .disconnected, .blocked("No."), .terminalClosed]
            for (phase, list, isListed, notice) in expected {
                #expect(DeviceWaitingPaneNotice(phase: phase, list: list, isListed: isListed) == notice, "\(phase) \(list) \(isListed)")
                // Whatever the pane showed before, and with the progress that Retry starts.
                for before in notices {
                    let status = DeviceTerminalAttachmentStatus()
                    status.show(before)
                    status.retry()
                    status.show(notice)
                    #expect(status.isConnecting == (notice == .connecting))
                    guard notice != .connecting else { continue }
                    #expect(status.presentation?.showsProgress == false)
                    #expect(status.presentation?.showsReconnectButton == (notice != .terminalClosed))
                    #expect((status.presentation?.detail == "No.") == (notice == .blocked("No.")))
                    #expect(status.presentation?.title == (notice == .terminalClosed ? "Terminal closed" : "Mac disconnected"))
                }
            }
        }

        /// Whether the catalog knows the terminal of a restored pane already.
        enum Pane: CaseIterable, Sendable { case pending, known }
        enum Ending: CaseIterable, Sendable { case blocked, idle }

        /// A Mac of the account whose link ends without a dial: the Devices service is too old, or the Mac is offline.
        @Test(arguments: Pane.allCases, Ending.allCases)
        func aRestoredPaneOfAnAccountMacEndsItsProgress(_ pane: Pane, _ ending: Ending) async throws {
            await start()
            let route = try CmxAttachRoute(
                id: "iroh", kind: .iroh,
                endpoint: .peer(
                    identity: CmxIrohPeerIdentity(endpointID: MobileHostAuthorizationTests.newMacID().hex), pathHints: []
                )
            )
            let record = DeviceDirectoryRecord(
                instance: SurfaceDeviceInstanceID(deviceID: UUID().uuidString, tag: "default"),
                deviceName: "Mac mini", platform: "mac", bundleID: nil,
                presenceState: ending == .idle ? .offline : .online, isPaired: ending == .blocked, lastSeenAt: nil,
                routes: ending == .blocked ? [route] : [], ownerUserID: "test", accountTrust: .sameAccount,
                controlPlaneSupport: .outdated
            )
            let link = DeviceLink(
                record: record,
                runtime: DeviceLinkRuntime(
                    provingTransport: CmxNetworkByteTransportFactory(),
                    routeSelector: DeviceRouteSelector(allowsIroh: true, allowsLegacyTailscale: false)
                ),
                authorization: RemoteMacLinkAuthorization()
            )
            let provider = DeviceSurfaceProvider(record: record, link: link, catalog: laptop.catalog)
            laptop.catalog.register(provider)
            provider.update(record: record)
            let terminal = SurfaceResourceID(machine: provider.machine, kind: .terminal, key: UUID().uuidString)
            if pane == .known {
                laptop.catalog.upsert(SurfaceResource(
                    id: terminal, title: "zsh", detail: nil, lifecycle: .unavailable, agent: nil, remoteWorkspace: nil,
                    port: nil, url: nil
                ), from: provider)
            }

            let manager = try #require(shared.workspace.owningTabManager)
            let restored = try #require(manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false))
            var snapshot = restored.sessionSnapshot(includeScrollback: false)
            snapshot.surfaceProjections = [SurfaceProjectionRecord(
                panelID: try #require(restored.focusedPanelId), resource: terminal
            )]
            restored.restoreSessionSnapshot(snapshot)
            let panel = try #require(restored.focusedPanelId)
            #expect((laptop.catalog.projection(forPanel: panel)?.resource == terminal) == (pane == .known))
            #expect((laptop.catalog.pendingRestoredProjections.projection(forPanel: panel) != nil) == (pane == .pending))

            // Restoring the pane is enough. Nothing else happens on this link.
            let status = try #require(restored.terminalPanel(for: panel)?.deviceAttachment)
            var reason: String?
            if case let .blocked(failure) = link.phase { reason = failure.message }
            #expect((reason != nil) == (ending == .blocked))
            #expect((link.phase == .idle) == (ending == .idle))
            #expect(status.blockedReason == reason)

            status.retry()
            #expect(status.presentation?.showsProgress == true)
            await laptop.wait { !status.isConnecting }
            #expect(status.blockedReason == reason)
            #expect(status.presentation?.showsReconnectButton == true)

            close(restored)
            provider.stop()
            laptop.catalog.unregister(machine: provider.machine)
            clearStagedPanes()
            await tearDown()
        }

        /// The link remembers its last list, so the pane never waits among the pending ones.
        @Test func aTabReopenedWhileItsHostRefusesSaysSo() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let mirror = try await laptop.open(shared.workspace, on: host)
            let entry = try closedTab(mirror.panel.id, in: mirror.workspace)
            try await host.host.remove(laptop.identity.id)
            _ = await laptop.waitUntilBlocked(id)
            let failure = try #require(laptop.entry(id)?.failure)

            let reopened = try #require(mirror.workspace.restoreClosedPanel(entry))
            #expect(laptop.catalog.pendingRestoredProjections.projection(forPanel: reopened) == nil)
            #expect(laptop.catalog.projection(forPanel: reopened) != nil)
            let status = try #require(mirror.workspace.terminalPanel(for: reopened)?.deviceAttachment)
            #expect(status.presentation?.detail == failure)

            let lookups = await laptop.resolver.names.count
            status.retry()
            await laptop.resolver.waitForLookups(lookups + 1)
            await laptop.wait { !status.isConnecting }
            #expect(status.presentation?.detail == laptop.entry(id)?.failure)
            close(mirror.workspace)
            await tearDown(host)
        }

        /// After a reconnect the last connection's list is still there, and it proves nothing.
        @Test func onlyAFreshListSaysThatATerminalIsClosed() async throws {
            let refusesLists = RemoteMacTestSwitch()
            let host = makeHost(handling: { request in
                guard request.method == "mobile.sync.fetch", refusesLists.isOn else { return nil }
                return .failure(MobileHostRPCError(code: "unavailable", message: "Not now"))
            })
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let mirror = try await laptop.open(shared.workspace, on: host)
            laptop.hosts.disconnect(id)
            refusesLists.turnOn()

            // A terminal that no list has.
            let shown = try closedTab(mirror.panel.id, in: mirror.workspace)
            let entry = ClosedPanelHistoryEntry(
                workspaceId: shown.workspaceId, paneId: shown.paneId, tabIndex: 0, snapshot: shown.snapshot,
                projection: SurfaceProjectionRecord(panelID: mirror.panel.id, resource: resource(UUID(), on: host))
            )
            let reopened = try #require(mirror.workspace.restoreClosedPanel(entry))
            let status = try #require(mirror.workspace.terminalPanel(for: reopened)?.deviceAttachment)
            var saidClosed = false
            let onChange = status.onChange
            status.onChange = {
                if status.isTerminalClosed { saidClosed = true }
                onChange?()
            }
            defer { status.onChange = nil }

            // The list is refused, so nobody knows. The progress ends anyway.
            laptop.hosts.connect(id)
            #expect(status.isConnecting)
            let link = try #require(laptop.provider(host)).link
            await laptop.wait { laptop.entry(id)?.phase == .connected && !status.isConnecting }
            #expect(link.terminalList == .failed)
            #expect(link.mirror.workspaces.hasState)
            #expect(!saidClosed)
            #expect(status.presentation?.title == "Mac disconnected")
            #expect(status.presentation?.showsReconnectButton == true)

            // Retry asks for the list again, and this time it comes.
            refusesLists.turnOff()
            status.retry()
            await laptop.wait { status.isTerminalClosed }
            #expect(link.terminalList == .current)
            #expect(!status.isConnecting)
            close(mirror.workspace)
            await tearDown(host)
        }

        /// The link was made anew, so the catalog doesn't know the pane, and its session is over.
        @Test func aPaneThatOutlivedItsSessionEndsItsProgress() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let mirror = try await laptop.open(shared.workspace, on: host)
            await laptop.restart()
            #expect(laptop.catalog.projectionIncludingPendingRestore(forPanel: mirror.panel.id) == nil)

            let status = try #require(mirror.panel.deviceAttachment)
            status.retry()
            #expect(status.isConnecting)
            await laptop.wait { laptop.entry(id)?.phase == .connected }
            #expect(!status.isConnecting)
            #expect(status.presentation?.showsReconnectButton == true)
            close(mirror.workspace)
            await tearDown(host)
        }

        /// What the history keeps when a mirrored tab closes.
        private func closedTab(_ panel: UUID, in workspace: Workspace) throws -> ClosedPanelHistoryEntry {
            ClosedPanelHistoryEntry(
                workspaceId: workspace.id, paneId: try #require(workspace.paneId(forPanelId: panel)).id, tabIndex: 0,
                snapshot: try #require(workspace.sessionSnapshot(includeScrollback: false).panels.first { $0.id == panel }),
                projection: laptop.catalog.projectionRecord(forPanel: panel)
            )
        }

        /// Mirrors the shared terminal in a new workspace, and moves that tab into the workspace's Dock.
        private func mirrorInDock(of host: RemoteMacTestHost) async throws -> (workspace: Workspace, panel: TerminalPanel) {
            await laptop.connect(try await laptop.addPairing(with: host))
            let source = try sharedPanel
            await laptop.wait { laptop.catalog.resources[resource(source.id, on: host)] != nil }
            let manager = try #require(shared.workspace.owningTabManager)
            let mixed = try #require(manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false))
            let mirrored = try await laptop.catalog.project(
                resource(source.id, on: host), into: .workspace(id: mixed.id, placement: .tab), focus: false,
                reuseExisting: false
            ).projection.panelID
            let dock = mixed.requiredDockSplitForTesting
            let dockPane = try #require(dock.bonsplitController.allPaneIds.first)
            #expect(AppDelegate.shared?.moveSurfaceIntoDock(
                sourceTabId: try #require(mixed.surfaceIdFromPanelId(mirrored)).uuid, destinationDock: dock,
                destination: .insert(targetPane: dockPane, targetIndex: nil)
            ) == true)
            let panel = try #require(dock.panels[mirrored] as? TerminalPanel)
            await laptop.wait { panel.deviceAttachment?.isConnected == true }
            return (mixed, panel)
        }

        /// A mirrored tab can be moved into a Dock, and works there. Once closed it stays closed.
        @Test func aMirroredTabClosedInADockDoesNotComeBackAsALocalShell() async throws {
            let host = makeHost()
            await start(host)
            let source = try sharedPanel
            let (mixed, panel) = try await mirrorInDock(of: host)
            let mirrored = panel.id
            let dock = mixed.requiredDockSplitForTesting
            let dockPane = try #require(dock.bonsplitController.allPaneIds.first)
            try laptop.type("echo from''dock\r", into: panel, of: host)
            await laptop.wait { text(of: source).contains("fromdock") }

            // A terminal of this Mac still comes back.
            let own = try #require(dock.newSurface(
                kind: .terminal, inPane: dockPane, workingDirectory: "/tmp", focus: false
            ))
            // Closed by the user, without the question that a busy terminal asks.
            panel.surface.setNeedsConfirmCloseOverrideForTesting(false)
            try #require(dock.panels[own] as? TerminalPanel).surface.setNeedsConfirmCloseOverrideForTesting(false)
            #expect(dock.closePanel(mirrored))
            #expect(!dock.reopenMostRecentlyClosedPanel())
            #expect(Set(dock.panels.keys) == [own])
            #expect(dock.closePanel(own))
            #expect(dock.reopenMostRecentlyClosedPanel())
            #expect(dock.panels.count == 1)

            dock.closeAllPanels()
            close(mixed)
            await tearDown(host)
        }

        /// Quitting saves the Dock. A restored Dock has nothing that could fill in another Mac's tab.
        @Test func aMirroredTabInADockIsNotSaved() async throws {
            let host = makeHost()
            await start(host)
            let (mixed, panel) = try await mirrorInDock(of: host)
            let dock = mixed.requiredDockSplitForTesting
            let dockPane = try #require(dock.bonsplitController.allPaneIds.first)
            let own = try #require(dock.newSurface(
                kind: .terminal, inPane: dockPane, workingDirectory: "/tmp", focus: false
            ))
            let cloud = try #require(dock.newSurface(
                kind: .terminal, inPane: dockPane, workingDirectory: "/tmp", focus: false
            ))
            dock.panels[cloud]?.retainTransferredSurfaceMachine(.cloud("vm"))
            #expect(dock.machineOwningSurface(cloud) == .cloud("vm"))
            #expect(Set(dock.panels.keys) == [panel.id, own, cloud])

            let saved = try #require(mixed.sessionSnapshot(includeScrollback: false).dock)
            #expect(Set(saved.panels.map(\.id)) == [own, cloud])
            // Without its link the tab still shows the other Mac's last output.
            laptop.hosts.stop()
            #expect(laptop.provider(host) == nil)
            let later = try #require(mixed.sessionSnapshot(includeScrollback: false).dock)
            #expect(Set(later.panels.map(\.id)) == [own, cloud])

            let restored = try restoreDock(saved, besides: mixed)
            #expect(restored.requiredDockSplitForTesting.panels.count == 2)
            closeDocks(mixed, restored)
            await tearDown(host)
        }

        /// Nothing is left to save, and the Dock still works after it is restored.
        @Test func aDockWithOnlyAMirroredTabIsSavedEmpty() async throws {
            let host = makeHost()
            await start(host)
            let (mixed, panel) = try await mirrorInDock(of: host)
            let dock = mixed.requiredDockSplitForTesting
            #expect(Set(dock.panels.keys) == [panel.id])
            let saved = try #require(mixed.sessionSnapshot(includeScrollback: false).dock)
            #expect(saved.panels.isEmpty)
            #expect(saved.focusedPanelId == nil)
            #expect(saved.sourceWorkspaceIdsByPanelId == nil)
            #expect(saved.layout == .pane(SessionPaneLayoutSnapshot(panelIds: [], selectedPanelId: nil)))

            let restored = try restoreDock(saved, besides: mixed)
            let restoredDock = restored.requiredDockSplitForTesting
            #expect(restoredDock.panels.isEmpty)
            let pane = try #require(restoredDock.bonsplitController.allPaneIds.first)
            #expect(restoredDock.bonsplitController.allPaneIds.count == 1)
            #expect(restoredDock.newSurface(kind: .terminal, inPane: pane, workingDirectory: "/tmp", focus: false) != nil)
            closeDocks(mixed, restored)
            await tearDown(host)
        }

        /// The half with the mirrored tab goes, and the other one gets the whole Dock.
        @Test func aSplitThatHeldOnlyAMirroredTabIsNotSaved() async throws {
            let host = makeHost()
            await start(host)
            let (mixed, panel) = try await mirrorInDock(of: host)
            let dock = mixed.requiredDockSplitForTesting
            let mirroredPane = try #require(dock.bonsplitController.allPaneIds.first)
            let own = try #require(dock.newSplit(
                kind: .terminal, orientation: .horizontal, insertFirst: false, sourcePanelId: panel.id,
                workingDirectory: "/tmp", focus: false
            ))
            #expect(dock.bonsplitController.allPaneIds.count == 2)
            #expect(dock.bonsplitController.tabs(inPane: mirroredPane).count == 1)
            let saved = try #require(mixed.sessionSnapshot(includeScrollback: false).dock)
            #expect(saved.panels.map(\.id) == [own])
            guard case let .pane(pane) = saved.layout else {
                Issue.record("The Dock is still split: \(saved.layout)")
                return
            }
            #expect(pane.panelIds == [own])
            #expect(pane.selectedPanelId == own)

            let restored = try restoreDock(saved, besides: mixed)
            #expect(restored.requiredDockSplitForTesting.panels.count == 1)
            #expect(restored.requiredDockSplitForTesting.bonsplitController.allPaneIds.count == 1)
            closeDocks(mixed, restored)
            await tearDown(host)
        }

        /// Restores a saved Dock in a new workspace.
        private func restoreDock(_ saved: SessionSplitContainerSnapshot, besides workspace: Workspace) throws -> Workspace {
            let manager = try #require(workspace.owningTabManager)
            let restored = try #require(manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false))
            restored.requiredDockSplitForTesting.restoreSessionSnapshot(saved)
            return restored
        }

        private func closeDocks(_ workspaces: Workspace...) {
            for workspace in workspaces {
                workspace.requiredDockSplitForTesting.closeAllPanels()
                close(workspace)
            }
        }

        /// The pane was never filled in, and the host can't be asked.
        @Test func removalClosesRestoredPanes() async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            let restored = try await restoreMirror(of: host) { await host.host.setAllowsConnections(false) }
            #expect(try await laptop.hosts.remove(id) == .hostStillListsThisMac)
            #expect(Workspace.liveWorkspace(id: restored.workspace.id) == nil)
            #expect(laptop.catalog.pendingRestoredProjections.machineIDs.isEmpty)
            #expect(shared.workspace.panels.count == 1)
            await tearDown(host)
        }
    }
}
