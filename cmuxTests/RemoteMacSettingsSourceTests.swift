import CmuxCloud
import CmuxRemoteMac
import CmuxSettings
import CmuxSettingsUI
import Foundation
import Network
import Observation
import Security
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

extension MobileHostAuthorizationTests {
    /// Fork: what the Remote Macs settings page gets from the app, with real hosts over loopback.
    @MainActor
    @Suite(.serialized, .exclusiveAppContext, .timeLimit(.minutes(2)))
    struct RemoteMacSettingsSourceTests {
        /// The page's side of the updates.
        @MainActor
        @Observable
        final class Page {
            private(set) var snapshot: RemoteMacsSettingsSnapshot?
            @ObservationIgnored private var task: Task<Void, Never>?

            init(_ actions: RemoteMacsSettingsActions) {
                let updates = actions.updates()
                task = Task { [weak self] in
                    for await snapshot in updates { self?.snapshot = snapshot }
                }
            }

            func close() { task?.cancel() }
        }

        private let laptop = RemoteMacTestLaptop()

        /// - Parameter clock: Measures the app's own limit. Without one, the limit is longer, for a busy Mac.
        private func source(
            _ host: RemoteMacTestHost, addresses: RemoteMacAddressBook? = nil, clock: (any Clock<Duration>)? = nil
        ) -> RemoteMacSettingsSource {
            var source = RemoteMacSettingsSource(
                host: host.host, hosts: laptop.hosts,
                addresses: addresses ?? RemoteMacAddressBook(
                    read: { RemoteMacLocalAddresses(localHostName: "studio", interfaces: []) },
                    findName: { _ in nil },
                    networkChanges: { AsyncStream { $0.finish() } }
                ),
                showConnectWindow: {}
            )
            if let clock { source.clock = clock } else { source.listenerLimit = .seconds(10) }
            return source
        }

        private func tearDown(_ hosts: RemoteMacTestHost...) async {
            laptop.tearDown()
            for host in hosts { await host.tearDown() }
        }

        // MARK: Updates

        @Test func updatesStartAtOnceAndFollowEveryChange() async throws {
            MobileRemoteControlPolicy.overrideForTesting = false
            defer { MobileRemoteControlPolicy.overrideForTesting = nil }
            let host = RemoteMacTestHost()
            let other = RemoteMacTestHost(
                registry: .shared,
                profile: RemoteMacProfile(name: "Studio", instanceTag: MobileHostIdentity.instanceTag())
            )
            await host.host.start()
            await laptop.hosts.start()
            let actions = source(host).actions
            var updates = actions.updates().makeAsyncIterator()
            #expect(await updates.next() == RemoteMacsSettingsSnapshot())
            let page = Page(actions)
            await host.wait { page.snapshot?.hostName == "studio.local" }

            // The setting and the port.
            await host.listenOnAFreePort()
            let port = Int(host.preferences.port)
            await host.wait { page.snapshot?.isAllowed == true && page.snapshot?.port == port }
            #expect(page.snapshot?.listenerMessage == nil)
            #expect(page.snapshot?.keepsAwake == false)
            actions.setKeepsAwake(true)
            await host.wait { page.snapshot?.keepsAwake == true }

            // A Mac that pairs, connects, and is removed.
            let identity = try await host.pairedLaptop()
            await host.wait { page.snapshot?.laptops.map(\.id) == [identity.id.hex] }
            #expect(page.snapshot?.laptops.first?.name == "Air")
            #expect(page.snapshot?.laptops.first?.pairedAt == host.host.laptops.first?.pairedAt)
            let client = try await host.connect(identity)
            await host.wait { page.snapshot?.laptops.first?.isConnected == true }
            await actions.removeLaptop(identity.id.hex)
            #expect(await client.messagesUntilEnd() == 0)
            await host.wait { page.snapshot?.laptops.isEmpty == true }

            // A host that this Mac connects to.
            await other.listen()
            let id = try await laptop.addPairing(with: other)
            await host.wait { page.snapshot?.hosts.map(\.id) == [id.hex] }
            #expect(page.snapshot?.hosts.first?.isConnected == false)
            await laptop.connect(id)
            await host.wait { page.snapshot?.hosts.first?.isConnected == true }

            // A policy, and then the setting again.
            MobileRemoteControlPolicy.overrideForTesting = true
            host.center.post(name: ManagedDevicePolicy.didChangeNotification, object: nil)
            await host.wait { page.snapshot?.managedMessage == "Your organization doesn't allow connections to this Mac." }
            #expect(page.snapshot?.isAllowed == true)
            MobileRemoteControlPolicy.overrideForTesting = false
            host.center.post(name: ManagedDevicePolicy.didChangeNotification, object: nil)
            await host.wait { page.snapshot?.managedMessage == nil }
            await actions.setAllowed(false)
            await host.wait { page.snapshot?.isAllowed == false }
            // Nothing listens now, so only the port itself changes.
            await actions.setPort(5000)
            await host.wait { page.snapshot?.port == 5000 }
            page.close()
            await tearDown(host, other)
        }

        /// Read off the main actor when the page opens and when the network changes, and at no other time.
        @Test func addressesFollowTheNetwork() async throws {
            let host = RemoteMacTestHost()
            let (changes, change) = AsyncStream<Void>.makeStream()
            let hasTailscale = RemoteMacTestSwitch(), wasOnMain = RemoteMacTestSwitch()
            let (reads, didRead) = AsyncStream<Void>.makeStream()
            let addresses = RemoteMacAddressBook(read: {
                if Thread.isMainThread { wasOnMain.turnOn() }
                didRead.yield()
                return RemoteMacLocalAddresses(localHostName: "studio", interfaces: hasTailscale.isOn ? [
                    RemoteMacInterfaceAddress(interface: "utun4", address: "100.101.102.103"),
                    RemoteMacInterfaceAddress(interface: "utun4", address: "fd7a:115c:a1e0::1"),
                ] : [])
            }, findName: { $0 == "100.101.102.103" ? "studio" : nil }, networkChanges: { changes })
            let actions = source(host, addresses: addresses).actions
            let page = Page(actions)
            await host.wait { page.snapshot?.hostName == "studio.local" }
            #expect(page.snapshot?.tailscaleAddress == nil)

            // Other changes don't read them again.
            hasTailscale.turnOn()
            await actions.setPort(5000)
            await host.wait { page.snapshot?.port == 5000 }
            #expect(page.snapshot?.tailscaleAddress == nil)
            change.yield()
            await host.wait { page.snapshot?.tailscaleAddress == "100.101.102.103" }
            await host.wait { page.snapshot?.tailscaleName == "studio" }
            page.close()
            didRead.finish()
            var count = 0
            for await _ in reads { count += 1 }
            #expect(count == 2)
            #expect(!wasOnMain.isOn)
            await tearDown(host)
        }

        /// The source belongs to the page, so nothing may keep it once the page is gone.
        @Test func updatesEndWithTheirConsumer() async throws {
            final class Probe: Sendable {
                let ended: AsyncStream<Void>
                private let end: AsyncStream<Void>.Continuation
                init() { (ended, end) = AsyncStream<Void>.makeStream() }
                deinit { end.finish() }
            }
            let host = RemoteMacTestHost()
            var probe: Probe? = Probe()
            let ended = try #require(probe).ended
            var page: Page? = Page(source(host, addresses: RemoteMacAddressBook(read: { [probe] in
                _ = probe
                return RemoteMacLocalAddresses(localHostName: "studio", interfaces: [])
            }, findName: { _ in nil })).actions)
            probe = nil
            await host.wait { page?.snapshot?.hostName == "studio.local" }
            page?.close()
            page = nil
            for await _ in ended {}
            await tearDown(host)
        }

        // MARK: Reasons why nobody can connect

        enum Reason: CaseIterable, Sendable { case off, policy, portInUse, key, unreadable, otherFailure }

        @Test(arguments: Reason.allCases)
        func pairingIsUnavailableWhileNothingListens(_ reason: Reason) async throws {
            MobileRemoteControlPolicy.overrideForTesting = false
            defer { MobileRemoteControlPolicy.overrideForTesting = nil }
            // No Mac has this address, which is reserved for documentation.
            let host = RemoteMacTestHost(address: reason == .otherFailure ? "192.0.2.1" : .ipv4(.loopback))
            let other = RemoteMacTestHost()
            let actions = source(host).actions
            let page = Page(actions)
            await host.host.start()
            let expected: String
            switch reason {
            case .off:
                expected = "Turn on \"Allow connections from my other Macs\" first."
            case .policy:
                await host.listenOnAFreePort()
                MobileRemoteControlPolicy.overrideForTesting = true
                host.center.post(name: ManagedDevicePolicy.didChangeNotification, object: nil)
                expected = "Your organization doesn't allow connections to this Mac."
                await host.wait { page.snapshot?.managedMessage == expected }
            case .portInUse:
                await other.listen()
                await actions.setPort(Int(other.preferences.port))
                await actions.setAllowed(true)
                await host.wait { page.snapshot?.listenerMessage != nil }
                expected = "Port \(other.preferences.port) is in use by another program, so no Mac can connect. Choose another port."
                #expect(page.snapshot?.listenerMessage == expected)
            case .key:
                host.keychain.fail(with: .unavailable(errSecInteractionNotAllowed))
                await actions.setAllowed(true)
                await host.wait { page.snapshot?.keyMessage != nil }
                expected = "dmux can't use this Mac's pairing key, so no Mac can connect. Unlock the login keychain, then turn this setting off and on."
                #expect(page.snapshot?.keyMessage == expected)
            case .unreadable:
                await host.listenOnAFreePort()
                try FileManager.default.createDirectory(at: host.folder, withIntermediateDirectories: true)
                try Data("damaged".utf8).write(to: host.pairingsFile)
                expected = "The list of paired Macs can't be read, so no Mac can connect."
            case .otherFailure:
                await actions.setPort(Int(UInt16.random(in: 30_000..<47_000)))
                await actions.setAllowed(true)
                await host.wait { page.snapshot?.listenerMessage != nil }
                expected = "dmux couldn't start accepting connections, so no Mac can connect. It tries again every few seconds."
                #expect(page.snapshot?.listenerMessage == expected)
            }
            #expect(await actions.startPairing() == .unavailable(expected))
            if reason == .unreadable { await host.wait { page.snapshot?.pairingsAreUnreadable == true } }

            // Turned off, the page has nothing to complain about.
            await actions.setAllowed(false)
            await host.wait { page.snapshot?.isAllowed == false }
            #expect(page.snapshot?.listenerMessage == nil)
            #expect(page.snapshot?.keyMessage == nil)
            page.close()
            await tearDown(host, other)
        }

        /// macOS shows a keychain prompt, so nothing listens yet.
        @Test func aCodeWaitsForTheListener() async throws {
            let host = RemoteMacTestHost(showsKeychainPrompt: true)
            let actions = source(host).actions
            let page = Page(actions)
            await host.host.start()
            // The port first, so the test never uses the one that the user's dmux listens on.
            await actions.setPort(Int(UInt16.random(in: 30_000..<47_000)))
            let turningOn = Task { await actions.setAllowed(true) }
            for await _ in host.keychain.asked { break }
            await host.wait { page.snapshot?.isAllowed == true }
            #expect(host.host.isStarting)
            #expect(page.snapshot?.listenerMessage == nil)
            #expect(page.snapshot?.keyMessage == nil)

            let clock = SidebarTestManualClock()
            let early = Task { await source(host, clock: clock).actions.startPairing() }
            await clock.waitUntilSleeping(for: .seconds(5))
            clock.advance(by: .seconds(5))
            #expect(await early.value == .unavailable(
                "dmux is still getting ready for connections. Try again in a moment."
            ))
            let offer = Task { await actions.startPairing() }
            for _ in 0..<20 { _ = try await host.store.pairings() }
            let answered = Date()
            host.keychain.answerPrompt()
            guard case let .code(_, expires) = await offer.value else {
                Issue.record("There is no code")
                return
            }
            #expect(!host.host.isStarting)
            // The time runs from when something listens.
            #expect(expires >= answered.addingTimeInterval(600))
            await turningOn.value
            page.close()
            await tearDown(host)
        }

        // MARK: Pairing and removing

        @Test func aCodePairsAMacAndItsNameIsAnnounced() async throws {
            let host = RemoteMacTestHost()
            let actions = source(host).actions
            // Subscribed before the host even listens.
            var names = actions.pairedNames().makeAsyncIterator()
            await host.listen()
            await actions.cancelPairing()

            let before = Date()
            guard case let .code(first, expires) = await actions.startPairing() else {
                Issue.record("There is no code")
                return
            }
            #expect(expires >= before.addingTimeInterval(600) && expires <= Date().addingTimeInterval(600))
            let dialer = host.dialer(for: laptop.identity)
            await actions.cancelPairing()
            await #expect(throws: RemoteMacConnectionError.codeNotAccepted) {
                try await dialer.pair(at: host.saved.address, code: try #require(PairingCode(typed: first.text)), name: "Air")
            }

            for name in ["Air", "Air again"] {
                guard case let .code(code, _) = await actions.startPairing() else {
                    Issue.record("There is no code")
                    return
                }
                #expect(code != first)
                _ = try await dialer.pair(
                    at: host.saved.address, code: try #require(PairingCode(typed: code.text)), name: name
                )
                #expect(await names.next() == name)
            }
            await actions.cancelPairing()
            await tearDown(host)
        }

        @Test func removalsSayWhatWentWrong() async throws {
            let host = RemoteMacTestHost(), away = RemoteMacTestHost()
            await host.listen()
            await laptop.hosts.start()
            let actions = source(host).actions
            let page = Page(actions)
            let identity = try await host.pairedLaptop()
            await host.wait { page.snapshot?.laptops.count == 1 }
            let paired = try #require(page.snapshot?.laptops.first)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: host.folder.path)
            await actions.removeLaptop(identity.id.hex)
            await actions.removeLaptop("unknown")
            await host.wait { page.snapshot?.laptopNotices.isEmpty == false }
            #expect(page.snapshot?.laptopNotices.map(\.text) == [paired.removalNotSavedMessage])
            #expect(page.snapshot?.hostNotices.isEmpty == true)

            // Nothing listens there.
            await away.host.setPort(1)
            let id = try await laptop.addPairing(with: away)
            await host.wait { page.snapshot?.hosts.count == 1 }
            let row = try #require(page.snapshot?.hosts.first)
            await laptop.resolver.hold()
            let removal = Task { await actions.removeHost(id.hex) }
            await host.wait { page.snapshot?.hosts.first?.isRemoving == true }
            await laptop.resolver.waitForLookups(1)
            await laptop.resolver.release()
            await removal.value
            await host.wait { page.snapshot?.hosts.isEmpty == true && page.snapshot?.hostNotices.isEmpty == false }
            #expect(page.snapshot?.hostNotices.map(\.text) == [row.stillListsThisMacMessage])

            // Both wait for the user, also on the next page.
            page.close()
            let next = Page(actions)
            await host.wait { next.snapshot?.laptopNotices.count == 1 && next.snapshot?.hostNotices.count == 1 }
            for notice in laptop.notices.unread { actions.dismissNotice(notice.id) }
            await host.wait { next.snapshot?.laptopNotices.isEmpty == true && next.snapshot?.hostNotices.isEmpty == true }
            next.close()
            await tearDown(host, away)
        }

        /// The page is gone by the time the host turns out to be away.
        @Test func aResultWithoutAPageIsAnAlert() async throws {
            let host = RemoteMacTestHost(), away = RemoteMacTestHost()
            await laptop.hosts.start()
            await away.host.setPort(1)
            let id = try await laptop.addPairing(with: away)
            let actions = source(host).actions
            let page = Page(actions)
            await host.wait { page.snapshot?.hosts.count == 1 }
            let row = try #require(page.snapshot?.hosts.first)
            await laptop.resolver.hold()
            let removal = Task { await actions.removeHost(id.hex) }
            await laptop.resolver.waitForLookups(1)
            page.close()
            // The app hears a little later that the page is gone.
            for _ in 0..<50 { _ = try await laptop.store.pairings() }
            await laptop.resolver.release()
            await laptop.wait { laptop.alerts.texts == [row.stillListsThisMacMessage] }
            await removal.value
            await laptop.wait { laptop.notices.unread.isEmpty }
            await tearDown(host, away)
        }

        @Test func onlyATailscaleAddressIsShownAsOne() {
            typealias Address = RemoteMacInterfaceAddress
            func tailscale(_ all: [Address]) -> String? {
                RemoteMacLocalAddresses(localHostName: nil, interfaces: all).tailscaleAddress
            }
            let home = [Address(interface: "en0", address: "192.168.1.20"), Address(interface: "en0", address: "fe80::1")]
            // An internet provider's address, for example on a phone's hotspot, and another VPN.
            let carrier = [Address(interface: "en1", address: "100.72.1.2"), Address(interface: "en1", address: "2001:db8::1")]
            let vpn = [Address(interface: "utun3", address: "100.80.0.9"), Address(interface: "utun3", address: "fd00::9")]
            let real = [
                Address(interface: "utun4", address: "100.101.102.103"),
                Address(interface: "utun4", address: "fd7a:115c:a1e0::6501:6667"),
            ]
            for others in [[], home, carrier, vpn, home + carrier + vpn] {
                #expect(tailscale(others) == nil)
                #expect(tailscale(others + real) == "100.101.102.103")
                #expect(tailscale(real + others) == "100.101.102.103")
            }
            #expect(RemoteMacLocalAddresses(localHostName: "studio", interfaces: []).hostName == "studio.local")
            #expect(RemoteMacLocalAddresses(localHostName: nil, interfaces: []).hostName.isEmpty)
        }
    }
}
