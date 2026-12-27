import AppKit
import CMUXMobileCore
import CmuxCloud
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

        /// A host that answers like the app. Its device ID is its own, so the hosts of two tests never mix.
        private func makeHost(name: String = "Studio", deviceID: String = UUID().uuidString) -> RemoteMacTestHost {
            RemoteMacTestHost(
                registry: .shared,
                profile: RemoteMacProfile(name: name, deviceID: deviceID, instanceTag: MobileHostIdentity.instanceTag()),
                handleLayout: { await MobileHostIrxRuntime.shared.deviceWorkspaceLayouts.handle($0) }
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

            // Disconnecting lasts until the user connects again.
            laptop.hosts.disconnect(id)
            #expect(laptop.entry(id)?.phase == .idle)
            await host.wait { host.host.connected.isEmpty }
            await laptop.connect(id)
            await tearDown(host)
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
            let old = RemoteMacProfile(
                name: "Studio", deviceID: UUID().uuidString, instanceTag: host.profile.instanceTag
            )
            let id = try await laptop.addPairing(with: host, profile: old)
            laptop.hosts.connect(id)
            let message = try #require(await laptop.waitUntilBlocked(id)).message
            #expect(message.contains("File > Connect to Remote dmux Host"))
            #expect(!message.contains("Settings"))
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

        /// The same Mac with a new key would share its panes with the old entry.
        @Test func aNewKeyNeedsTheOldPairingRemovedFirst() async throws {
            let host = makeHost(), renewed = makeHost(deviceID: host.profile.deviceID)
            await start(renewed)
            let id = try await laptop.addPairing(with: host)
            let code = try await renewed.host.startPairing()
            await #expect(throws: RemoteMacHosts.Failure.pairedWithAnotherKey(name: "Studio")) {
                try await laptop.hosts.pair(address: "studio.local:\(renewed.preferences.port)", code: code.display)
            }
            #expect(laptop.hosts.entries.map(\.id) == [id])
            #expect(try await laptop.store.pairings().hosts.map(\.id) == [id])
            // The host doesn't list a Mac that didn't save it.
            #expect(try await renewed.store.pairings().laptops.isEmpty)
            await tearDown(host, renewed)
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
            stagePane(of: .device(SurfaceDeviceInstanceID(deviceID: UUID().uuidString, tag: "default")))
            laptop.hosts.connectRestoredHosts()
            await laptop.wait { laptop.entry(id)?.phase == .connected }
            #expect(await laptop.resolver.names == ["first.local"])
            #expect(laptop.entry(other)?.phase == .idle)
            #expect(second.requests.all.isEmpty)
            laptop.catalog.pendingRestoredProjections = SurfaceProjectionRestoreStore()
            await tearDown(first, second)
        }

        @Test func withoutRestoredPanesNothingIsRead() async throws {
            laptop.hosts.connectRestoredHosts()
            #expect(laptop.keychain.reads == 0)
            // With panes but without pairings, there is still no reason to ask for the key.
            stagePane(of: .device(SurfaceDeviceInstanceID(deviceID: UUID().uuidString, tag: "default")))
            await start()
            laptop.hosts.connectRestoredHosts()
            for _ in 0..<20 { _ = try await laptop.store.pairings() }
            #expect(laptop.keychain.reads == 0)
            #expect(!FileManager.default.fileExists(atPath: laptop.folder.path))
            laptop.catalog.pendingRestoredProjections = SurfaceProjectionRestoreStore()
            await tearDown()
        }

        private func stagePane(of machine: SurfaceMachineID) {
            laptop.catalog.pendingRestoredProjections.stage(
                SurfaceProjectionRecord(
                    panelID: UUID(), resource: SurfaceResourceID(machine: machine, kind: .terminal, key: UUID().uuidString)
                ),
                workspaceID: shared.id
            )
        }

        enum Restored: CaseIterable, Sendable { case fillsIn, saysWhyNot, isRemoved }

        /// The app's own save and restore of a mirrored workspace.
        @Test(arguments: Restored.allCases)
        func aRestoredWorkspace(_ outcome: Restored) async throws {
            let host = makeHost()
            await start(host)
            let id = try await laptop.addPairing(with: host)
            await laptop.connect(id)
            let mirror = try await laptop.open(shared.workspace, on: host)
            let snapshot = mirror.workspace.sessionSnapshot(includeScrollback: false)
            #expect(snapshot.surfaceProjections?.map(\.resource.machine) == [laptop.machine(host)])
            let manager = try #require(mirror.workspace.owningTabManager)
            manager.closeWorkspace(mirror.workspace, recordHistory: false)

            await laptop.restart()
            let restored = try #require(manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false))
            restored.restoreSessionSnapshot(snapshot)
            #expect(laptop.catalog.pendingRestoredProjections.machineIDs == [laptop.machine(host)])
            if outcome == .saysWhyNot { try await host.host.remove(laptop.identity.id) }

            switch outcome {
            case .fillsIn:
                laptop.hosts.connectRestoredHosts()
                await laptop.wait {
                    guard let pane = laptop.panes(of: host).first else { return false }
                    return restored.terminalPanel(for: pane.panelID)?.deviceAttachment?.isConnected == true
                }
                #expect(restored.panels.count == 1)
            case .saysWhyNot:
                laptop.hosts.connectRestoredHosts()
                _ = await laptop.waitUntilBlocked(id)
                let status = try #require(restored.focusedPanelId.flatMap(restored.terminalPanel)?.deviceAttachment)
                #expect(status.presentation?.detail == laptop.entry(id)?.failure)
                // Retry in the pane reaches the link, and doesn't show progress forever.
                let answers = await laptop.resolver.names.count
                status.retry()
                #expect(status.isConnecting)
                await laptop.wait { !status.isConnecting }
                #expect(await laptop.resolver.names.count == answers + 1)
            case .isRemoved:
                // The pane was never filled in, and there is no link.
                #expect(try await laptop.hosts.remove(id) == .removedOnBoth)
                #expect(Workspace.liveWorkspace(id: restored.id) == nil)
                #expect(laptop.catalog.pendingRestoredProjections.machineIDs.isEmpty)
                #expect(shared.workspace.panels.count == 1)
            }
            if Workspace.liveWorkspace(id: restored.id) != nil {
                manager.closeWorkspace(restored, recordHistory: false)
            }
            await tearDown(host)
        }
    }
}
