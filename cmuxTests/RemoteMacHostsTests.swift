import AppKit
import CMUXMobileCore
import CmuxCloud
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
        private func makeHost(name: String = "Studio") -> RemoteMacTestHost {
            RemoteMacTestHost(
                registry: .shared,
                profile: RemoteMacProfile(name: name, instanceTag: MobileHostIdentity.instanceTag()),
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
            let entry = ClosedPanelHistoryEntry(
                workspaceId: mirror.id, paneId: try #require(mirror.paneId(forPanelId: closing)).id, tabIndex: 0,
                snapshot: try #require(mirror.sessionSnapshot(includeScrollback: false).panels.first { $0.id == closing }),
                projection: laptop.catalog.projectionRecord(forPanel: closing)
            )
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

        /// Without the account's Devices service there is no dial, so the link gives up at once.
        @Test func aRestoredPaneOfAnAccountMacEndsItsProgress() async throws {
            await start()
            let instance = SurfaceDeviceInstanceID(deviceID: UUID().uuidString, tag: "default")
            let record = DeviceDirectoryRecord(
                instance: instance, deviceName: "Mac mini", platform: "mac", bundleID: nil,
                presenceState: .online, isPaired: true, lastSeenAt: nil,
                routes: [try CmxAttachRoute(
                    id: "iroh", kind: .iroh,
                    endpoint: .peer(
                        identity: CmxIrohPeerIdentity(endpointID: MobileHostAuthorizationTests.newMacID().hex), pathHints: []
                    )
                )],
                ownerUserID: "test", accountTrust: .sameAccount, controlPlaneSupport: .outdated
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

            let manager = try #require(shared.workspace.owningTabManager)
            let restored = try #require(manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false))
            var snapshot = restored.sessionSnapshot(includeScrollback: false)
            snapshot.surfaceProjections = [SurfaceProjectionRecord(
                panelID: try #require(restored.focusedPanelId),
                resource: SurfaceResourceID(machine: provider.machine, kind: .terminal, key: UUID().uuidString)
            )]
            restored.restoreSessionSnapshot(snapshot)
            provider.update(record: record)
            guard case let .blocked(failure) = link.phase else {
                Issue.record("The link is \(link.phase)")
                return
            }
            let status = try #require(restored.focusedPanelId.flatMap(restored.terminalPanel)?.deviceAttachment)
            #expect(status.presentation?.detail == failure.message)

            status.retry()
            #expect(status.presentation?.showsProgress == true)
            await laptop.wait { !status.isConnecting }
            #expect(status.presentation?.detail == failure.message)
            #expect(status.presentation?.showsReconnectButton == true)

            close(restored)
            provider.stop()
            laptop.catalog.unregister(machine: provider.machine)
            await tearDown()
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

            let manager = try #require(mixed.owningTabManager)
            let restored = try #require(manager.addWorkspaceIfActive(autoWelcomeIfNeeded: false))
            restored.requiredDockSplitForTesting.restoreSessionSnapshot(saved)
            #expect(restored.requiredDockSplitForTesting.panels.count == 2)

            for workspace in [mixed, restored] {
                workspace.requiredDockSplitForTesting.closeAllPanels()
                close(workspace)
            }
            await tearDown(host)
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
