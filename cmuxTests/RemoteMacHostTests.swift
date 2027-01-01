import CMUXMobileCore
@testable import CmuxRemoteMac
import CmuxSettings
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
    /// Fork: the whole host over loopback, with real TLS and a real pairings file.
    /// Nested because every connection reports to the shared host service.
    @MainActor
    @Suite(.serialized, .timeLimit(.minutes(1)))
    struct RemoteMacHostTests {
        // MARK: Ending access

        @Test func removalEndsOnlyThatMacsConnections() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            let (removed, kept) = (try await test.pairedLaptop(), try await test.pairedLaptop())
            let first = try await test.connect(removed), second = try await test.connect(removed)
            let other = try await test.connect(kept)
            #expect(test.registry.count == 3)
            await test.wait { test.host.connected == [removed.id, kept.id] && test.host.laptops.count == 2 }

            try await test.host.remove(removed.id)

            #expect(test.host.laptops.map(\.id) == [kept.id])
            #expect(test.registry.count == 1)
            #expect(await first.messagesUntilEnd() == 0)
            #expect(await second.messagesUntilEnd() == 0)
            #expect(await other.isAnswered())
            await test.wait { test.host.connected == [kept.id] }
            await #expect(throws: RemoteMacConnectionError.notPaired) { try await test.connect(removed) }
            await test.tearDown()
        }

        @Test func turningTheSettingOffEndsThemAll() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            let laptops = [try await test.pairedLaptop(), try await test.pairedLaptop()]
            let clients = [try await test.connect(laptops[0]), try await test.connect(laptops[1])]

            await test.host.setAllowsConnections(false)

            for client in clients { #expect(await client.messagesUntilEnd() == 0) }
            #expect(test.registry.count == 0)
            await test.wait { test.host.state == .stopped }
            await #expect(throws: RemoteMacConnectionError.unreachable) { try await test.connect(laptops[0]) }
            #expect(try await test.store.pairings().laptops.map(\.id) == laptops.map(\.id))

            await test.host.setAllowsConnections(true)
            await test.wait { test.host.state == .listening(port: test.preferences.port) }
            #expect(try await test.connect(laptops[0]).isAnswered())
            await test.tearDown()
        }

        @Test func policyEndsThemAndStopsListening() async throws {
            MobileRemoteControlPolicy.overrideForTesting = false
            defer { MobileRemoteControlPolicy.overrideForTesting = nil }
            let test = RemoteMacTestHost()
            await test.listen()
            let laptop = try await test.pairedLaptop()
            let client = try await test.connect(laptop)

            MobileRemoteControlPolicy.overrideForTesting = true
            test.center.post(name: ManagedDevicePolicy.didChangeNotification, object: nil)

            #expect(await client.messagesUntilEnd() == 0)
            await test.wait { test.host.state == .stopped }
            #expect(test.registry.count == 0)
            #expect(test.preferences.allowsConnections)
            await #expect(throws: RemoteMacHost.PairingError.connectionsNotAllowed) { try await test.host.startPairing() }

            MobileRemoteControlPolicy.overrideForTesting = false
            test.center.post(name: ManagedDevicePolicy.didChangeNotification, object: nil)
            await test.wait { test.host.state == .listening(port: test.preferences.port) }
            #expect(try await test.connect(laptop).isAnswered())
            await test.tearDown()
        }

        @Test func aBanAtStartKeepsTheHostFromListening() async throws {
            MobileRemoteControlPolicy.overrideForTesting = true
            defer { MobileRemoteControlPolicy.overrideForTesting = nil }
            let test = RemoteMacTestHost()
            test.preferences.allowsConnections = true
            await test.host.start()
            #expect(test.host.state == .stopped)
            #expect(test.keychain.reads == 0)
            await test.tearDown()
        }

        enum End: CaseIterable, Sendable { case removal, setting, policy, stop }

        /// The listener let the Mac in, and access ended before the app had the connection.
        /// Nothing can find a connection that isn't registered yet, so serving it has to refuse.
        @Test(arguments: End.allCases)
        func accessThatEndedBeforeRegisteringLeavesNoConnection(_ end: End) async throws {
            MobileRemoteControlPolicy.overrideForTesting = false
            defer { MobileRemoteControlPolicy.overrideForTesting = nil }
            let test = RemoteMacTestHost()
            await test.listen()
            let laptop = PairedLaptop(id: try await test.pairedLaptop().id, name: "Air", pairedAt: Date())
            switch end {
            case .removal: try await test.host.remove(laptop.id)
            case .setting: await test.host.setAllowsConnections(false)
            case .policy: MobileRemoteControlPolicy.overrideForTesting = true
            case .stop: await test.host.stop()
            }

            let ends = MemoryByteTransport.pair()
            let client = PairedMacTestClient(ends.laptop)
            let serving = Task { await test.host.serve(ends.host, for: laptop) }
            #expect(await !client.isAnswered())
            #expect(await client.messagesUntilEnd() == 0)
            await serving.value
            #expect(test.registry.count == 0)
            #expect(test.host.connected.isEmpty)
            await test.tearDown()
        }

        /// The same at the same time, with the removal starting a little later in each round.
        @Test func servingWhileRemovingLeavesNoConnection() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            for delay in 0..<40 {
                let laptop = PairedLaptop(id: try await test.pairedLaptop().id, name: "Air", pairedAt: Date())
                let ends = MemoryByteTransport.pair()
                let client = PairedMacTestClient(ends.laptop)
                let serving = Task { await test.host.serve(ends.host, for: laptop) }
                for _ in 0..<delay { await Task.yield() }
                try await test.host.remove(laptop.id)
                let messages = await client.messagesUntilEnd()
                #expect(messages == 0, "after \(delay) turns")
                guard messages == 0 else { break }
                await serving.value
                #expect(test.registry.count == 0)
            }
            await test.tearDown()
        }

        @Test func removedMacGetsNoMoreEvents() async throws {
            // Events go to the connections in the shared registry.
            let test = RemoteMacTestHost(registry: .shared)
            await test.listen()
            let (removed, unlisted) = (try await test.pairedLaptop(), try await test.pairedLaptop())
            let leaving = try await test.connect(removed), open = try await test.connect(unlisted)
            let staying = try await test.connect(try await test.pairedLaptop())
            for client in [leaving, open, staying] {
                #expect(try await client.subscribe(to: "workspace.updated").errorCode == nil)
            }
            MobileHostService.emitEvent(topic: "workspace.updated", payload: ["mark": "before"])
            for client in [leaving, open, staying] { try await client.waitForEvent(marked: "before") }

            // Leaving the registry is enough. This connection stays open, and still gets no event.
            let connections = test.registry.removePairedMacs(unlisted.id)
            MobileHostService.emitEvent(topic: "workspace.updated", payload: ["mark": "unlisted"])
            try await staying.waitForEvent(marked: "unlisted")
            #expect(await open.isAnswered())
            #expect(!open.hasEvent(marked: "unlisted"))
            for connection in connections { await connection.close(reason: "test") }

            try await test.host.remove(removed.id)
            MobileHostService.emitEvent(topic: "workspace.updated", payload: ["mark": "after"])

            try await staying.waitForEvent(marked: "after")
            #expect(await leaving.messagesUntilEnd() != nil)
            #expect(!leaving.hasEvent(marked: "after"))
            await test.tearDown()
        }

        @Test func removalThatCannotBeSavedStillEndsAccess() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            let laptop = try await test.pairedLaptop()
            let client = try await test.connect(laptop)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: test.folder.path)

            await #expect(throws: PairedMacStoreError.notSaved) { try await test.host.remove(laptop.id) }

            #expect(await client.messagesUntilEnd() == 0)
            #expect(test.host.laptops.isEmpty)
            await #expect(throws: RemoteMacConnectionError.notPaired) { try await test.connect(laptop) }
            await test.tearDown()
        }

        @Test func aLaptopThatUnpairsLosesItsConnections() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            let laptop = try await test.pairedLaptop()
            let client = try await test.connect(laptop)
            try await test.dialer(for: laptop).unpair(from: test.saved)
            #expect(await client.messagesUntilEnd() == 0)
            await test.wait { test.host.laptops.isEmpty && test.host.connected.isEmpty }
            await test.tearDown()
        }

        /// The file can't be written, so the laptop hears that it failed. Its access ends anyway.
        @Test func anUnpairingThatCannotBeSavedStillEndsAccess() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            let laptop = try await test.pairedLaptop()
            let client = try await test.connect(laptop)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: test.folder.path)
            await #expect(throws: RemoteMacConnectionError.unavailable) {
                try await test.dialer(for: laptop).unpair(from: test.saved)
            }
            #expect(await client.messagesUntilEnd() == 0)
            #expect(test.registry.count == 0)
            await test.tearDown()
        }

        enum Unnoticed: CaseIterable, Sendable { case setting, policy }

        /// Nothing told the host. The next request from any Mac finds out, and then the idle ones go too.
        @Test(arguments: Unnoticed.allCases)
        func anEndThatNobodyAnnouncedIsFoundByTheNextRequest(_ end: Unnoticed) async throws {
            MobileRemoteControlPolicy.overrideForTesting = false
            defer { MobileRemoteControlPolicy.overrideForTesting = nil }
            let test = RemoteMacTestHost()
            await test.listen()
            let active = try await test.connect(try await test.pairedLaptop())
            let idle = try await test.connect(try await test.pairedLaptop())
            switch end {
            case .setting: test.preferences.allowsConnections = false
            case .policy: MobileRemoteControlPolicy.overrideForTesting = true
            }
            #expect(await !active.isAnswered())
            #expect(test.registry.count == 0)
            #expect(await idle.messagesUntilEnd() == 0)
            await test.tearDown()
        }

        // MARK: The pairings file

        @Test func aDamagedFileEndsAccessAndIsReported() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            let laptop = try await test.pairedLaptop()
            let active = try await test.connect(laptop), silent = try await test.connect(laptop)
            let good = try Data(contentsOf: test.pairingsFile)
            #expect(!test.host.pairingsAreUnreadable)
            try Data("damaged".utf8).write(to: test.pairingsFile)

            // The next request finds out, and then nobody stays connected.
            #expect(await !active.isAnswered())
            #expect(await silent.messagesUntilEnd() == 0)
            #expect(test.host.pairingsAreUnreadable)
            #expect(test.registry.count == 0)
            await #expect(throws: RemoteMacConnectionError.unavailable) { try await test.connect(laptop) }
            await #expect(throws: PairedMacStoreError.unreadable) { try await test.host.startPairing() }
            #expect(try Data(contentsOf: test.pairingsFile) == Data("damaged".utf8))

            try good.write(to: test.pairingsFile)
            #expect(try await test.connect(laptop).isAnswered())
            #expect(!test.host.pairingsAreUnreadable)
            await test.tearDown()
        }

        @Test func removalFromADamagedFileEndsAccess() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            let laptop = try await test.pairedLaptop()
            let client = try await test.connect(laptop)
            await test.wait { test.host.laptops.count == 1 }
            let good = try Data(contentsOf: test.pairingsFile)
            try Data("damaged".utf8).write(to: test.pairingsFile)

            await #expect(throws: PairedMacStoreError.unreadable) { try await test.host.remove(laptop.id) }

            #expect(await client.messagesUntilEnd() == 0)
            #expect(test.host.pairingsAreUnreadable)
            #expect(test.host.laptops.isEmpty)
            // The removal holds even when the old file comes back.
            try good.write(to: test.pairingsFile)
            await #expect(throws: RemoteMacConnectionError.notPaired) { try await test.connect(laptop) }
            await test.tearDown()
        }

        @Test func aDamagedFileIsReportedAtStart() async throws {
            let test = RemoteMacTestHost()
            try FileManager.default.createDirectory(at: test.folder, withIntermediateDirectories: true)
            try Data("damaged".utf8).write(to: test.pairingsFile)
            await test.host.start()
            #expect(test.host.pairingsAreUnreadable)
            await test.tearDown()
        }

        /// Whoever changes the list, a Mac that is no longer on it loses its connection.
        @Test func aPairingRemovedElsewhereEndsTheConnection() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            let laptop = try await test.pairedLaptop()
            let client = try await test.connect(laptop)
            try await test.store.removeLaptop(laptop.id)
            #expect(await client.messagesUntilEnd() == 0)
            await test.wait { test.host.laptops.isEmpty }
            await test.tearDown()
        }

        // MARK: Listening

        @Test func offByDefaultAndNotInTheSettingsCatalog() throws {
            let suite = "remote-mac-defaults-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let preferences = RemoteMacPreferences(defaults: defaults, domain: suite)
            #expect(!preferences.allowsConnections)
            #expect(preferences.port == 47611)
            #expect(!preferences.keepsAwake)
            defaults.set("YES", forKey: "remoteMac.allowsConnections")
            #expect(!preferences.allowsConnections)
            for port in [0, -1, 65536] {
                defaults.set(port, forKey: "remoteMac.port")
                #expect(preferences.port == 47611)
            }

            preferences.allowsConnections = true
            preferences.port = 5000
            #expect(defaults.object(forKey: "remoteMac.allowsConnections") as? Bool == true)
            #expect(RemoteMacPreferences(defaults: defaults, domain: suite).port == 5000)

            var names = SettingCatalog().all.flatMap { key -> [String] in
                guard case let .userDefaults(name, _, legacy) = key.kind else { return [key.id] }
                return [key.id, name] + legacy
            }
            #expect(names.count > 100)
            names += CmuxSettingsFileStore.supportedSettingsJSONPaths
            let methods = TerminalController.shared.v2CapabilitiesWithBrowserDesignMode(params: [:])["methods"] as? [String] ?? []
            #expect(methods.count > 100)
            names += methods
            let reachable = names.filter {
                let name = $0.lowercased().replacingOccurrences(of: "_", with: "")
                return name.contains("remotemac") || name.contains("pairedmac")
            }
            #expect(reachable.isEmpty)
        }

        /// Launch arguments outrank saved values, and `<true/>` arrives as a real Boolean.
        @Test func launchArgumentsAreIgnored() throws {
            let suite = "remote-mac-arguments-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            defer {
                defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
                defaults.removePersistentDomain(forName: suite)
            }
            let preferences = RemoteMacPreferences(defaults: defaults, domain: suite)
            func launch(allows: String, port: String) throws {
                let plist = "<plist version=\"1.0\"><dict><key>allows</key>\(allows)<key>port</key>\(port)</dict></plist>"
                let values = try #require(
                    PropertyListSerialization.propertyList(from: Data(plist.utf8), format: nil) as? [String: Any]
                )
                defaults.setVolatileDomain(
                    arguments.merging(["remoteMac.allowsConnections": values["allows"]!, "remoteMac.port": values["port"]!]) { $1 },
                    forName: UserDefaults.argumentDomain
                )
            }
            for allows in ["<true/>", "<integer>1</integer>", "<string>YES</string>"] {
                preferences.allowsConnections = false
                preferences.port = 47611
                try launch(allows: allows, port: "<integer>5000</integer>")
                #expect(defaults.object(forKey: "remoteMac.port") as? Int == 5000)
                #expect(!preferences.allowsConnections, "\(allows)")
                #expect(preferences.port == 47611)
                // The app's own switch works in that launch, in both directions.
                preferences.allowsConnections = true
                preferences.port = 6000
                #expect(preferences.allowsConnections)
                #expect(preferences.port == 6000)
                preferences.allowsConnections = false
                #expect(!preferences.allowsConnections)
            }
            try launch(allows: "<false/>", port: "<integer>5000</integer>")
            preferences.allowsConnections = true
            #expect(preferences.allowsConnections)
        }

        @Test func lockedKeychainThenRetry() async throws {
            let test = RemoteMacTestHost()
            let laptop = try await test.pairedLaptop()
            test.keychain.fail(with: .unavailable(errSecInteractionNotAllowed))
            await test.host.start()
            await test.host.setAllowsConnections(true)
            #expect(test.host.keyError == .unavailable(errSecInteractionNotAllowed))
            #expect(test.host.state == .stopped)
            await #expect(throws: RemoteMacKeyError.unavailable(errSecInteractionNotAllowed)) {
                try await test.host.startPairing()
            }

            await test.host.setAllowsConnections(false)
            #expect(test.host.keyError == nil)
            test.keychain.fail(with: nil)
            await test.listen()
            #expect(test.host.keyError == nil)
            #expect(try await test.connect(laptop).isAnswered())
            await test.tearDown()
        }

        /// macOS can show a keychain prompt for as long as it likes.
        @Test func turningOffDuringAKeychainPromptWins() async throws {
            let test = RemoteMacTestHost(showsKeychainPrompt: true)
            await test.host.start()
            let turningOn = Task { await test.host.setAllowsConnections(true) }
            for await _ in test.keychain.asked { break }
            // The main actor is free, and waiting isn't an error.
            #expect(test.host.keyError == nil)
            #expect(test.host.state == .stopped)
            await test.host.setAllowsConnections(false)

            test.keychain.answerPrompt()
            await turningOn.value
            #expect(test.host.state == .stopped)
            #expect(test.activities == 0)

            // The key is known now, so there is no second prompt.
            await test.listen()
            #expect(test.keychain.reads == 1)
            await test.tearDown()
        }

        @Test func listeningKeepsAppNapAway() async throws {
            let test = RemoteMacTestHost()
            await test.host.start()
            #expect(test.activities == 0)
            await test.listen()
            #expect(test.activities == 1)
            await test.host.setAllowsConnections(false)
            await test.wait { test.host.state == .stopped }
            #expect(test.activities == 0)
            await test.tearDown()
        }

        @Test func anotherPortReplacesOneThatIsInUse() async throws {
            let first = RemoteMacTestHost(), second = RemoteMacTestHost()
            await first.listen()
            await second.host.start()
            await second.host.setPort(first.preferences.port)
            await second.host.setAllowsConnections(true)
            await second.wait { second.host.state == .portInUse(first.preferences.port) }
            #expect(second.activities == 0)
            await second.listenOnAFreePort()
            #expect(try await second.connect(second.pairedLaptop()).isAnswered())
            await first.tearDown()
            await second.tearDown()
        }

        /// The setting, the listener and the power all have to agree.
        @Test func staysAwakeOnlyWhileListeningOnPowerWithTheSetting() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            test.power.yield(true)
            // Off by default. What comes after the power change shows that it has arrived.
            test.host.setKeepsAwake(true)
            await test.waitForSleepActivities(1)
            #expect(test.preferences.keepsAwake)

            test.power.yield(false)
            await test.waitForSleepActivities(0)
            test.power.yield(true)
            await test.waitForSleepActivities(1)
            test.power.yield(true)

            test.host.setKeepsAwake(false)
            #expect(test.sleepActivities == 0)
            test.host.setKeepsAwake(true)
            #expect(test.sleepActivities == 1)

            await test.host.setAllowsConnections(false)
            await test.waitForSleepActivities(0)
            await test.listenOnAFreePort()
            await test.waitForSleepActivities(1)
            // App Nap has its own activity.
            #expect(test.activities == 1)
            await test.tearDown()
            await test.waitForSleepActivities(0)
        }

        @Test func sleepsAsUsualWithoutTheSetting() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            test.power.yield(true)
            let laptop = try await test.pairedLaptop()
            #expect(try await test.connect(laptop).isAnswered())
            #expect(test.sleepActivities == 0)
            // The power was known all along.
            test.host.setKeepsAwake(true)
            await test.waitForSleepActivities(1)
            await test.tearDown()
        }

        enum HostEnd: CaseIterable, Sendable { case policy, quit, stop }

        @Test(arguments: HostEnd.allCases)
        func anEndOfListeningEndsTheAnnouncementAndLetsTheMacSleep(_ end: HostEnd) async throws {
            MobileRemoteControlPolicy.overrideForTesting = false
            defer { MobileRemoteControlPolicy.overrideForTesting = nil }
            let test = RemoteMacTestHost()
            await test.listen()
            test.power.yield(true)
            test.host.setKeepsAwake(true)
            _ = try await test.host.startPairing()
            await test.waitForSleepActivities(1)
            await test.waitForAnnouncedPorts([test.preferences.port])
            switch end {
            case .policy:
                MobileRemoteControlPolicy.overrideForTesting = true
                test.center.post(name: ManagedDevicePolicy.didChangeNotification, object: nil)
            case .quit: test.host.setQuitting(true)
            case .stop: await test.host.stop()
            }
            await test.waitForSleepActivities(0)
            await test.waitForAnnouncedPorts([])
            #expect(test.preferences.keepsAwake)
            await test.tearDown()
        }

        // MARK: Being found

        /// The rest of the time, nobody on the network is told that this Mac accepts connections.
        @Test func isAnnouncedOnlyWhileACodeWorks() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            #expect(test.announcedPorts.isEmpty)
            _ = try await test.host.startPairing()
            await test.waitForAnnouncedPorts([test.preferences.port])
            #expect(test.announcedName == "Studio")
            _ = try await test.host.startPairing()
            await test.host.cancelPairing()
            await test.waitForAnnouncedPorts([])

            // The one who knows the code has come.
            let code = try await test.host.startPairing()
            await test.waitForAnnouncedPorts([test.preferences.port])
            let laptop = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())
            _ = try await test.dialer(for: laptop).pair(at: test.saved.address, code: code, name: "Air")
            await test.waitForAnnouncedPorts([])

            // Another port, with the same code.
            _ = try await test.host.startPairing()
            let old = test.preferences.port
            await test.waitForAnnouncedPorts([old])
            await test.listenOnAFreePort()
            #expect(test.preferences.port != old)
            await test.waitForAnnouncedPorts([test.preferences.port])

            await test.host.setAllowsConnections(false)
            await test.waitForAnnouncedPorts([])
            await test.tearDown()
        }

        // MARK: Pairing

        @Test func pairsAndServesANewLaptop() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            let laptop = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())
            let code = try await test.host.startPairing()
            let saved = try await test.dialer(for: laptop).pair(at: test.saved.address, code: code, name: "Air")
            #expect(saved.profile == RemoteMacTestHost.profile)
            await test.wait { test.host.laptops.map(\.name) == ["Air"] }

            let client = try await test.connect(laptop)
            let status = try await client.request("mobile.host.status")
            // The key that the laptop checks, and nothing that the host could make up.
            #expect(status.result["mac_device_id"] as? String == test.identity.id.hex)
            await test.tearDown()
        }

        @Test func aCodeEndsWithTheSettingAndWhenCanceled() async throws {
            let test = RemoteMacTestHost()
            await test.listen()
            let laptop = RemoteMacIdentity(privateKey: P256.Signing.PrivateKey())
            let canceled = try await test.host.startPairing()
            await test.host.cancelPairing()
            let turnedOff = try await test.host.startPairing()
            await test.host.setAllowsConnections(false)
            await #expect(throws: RemoteMacHost.PairingError.connectionsNotAllowed) { try await test.host.startPairing() }
            await test.listen()
            for code in [canceled, turnedOff] {
                await #expect(throws: RemoteMacConnectionError.codeNotAccepted) {
                    try await test.dialer(for: laptop).pair(at: test.saved.address, code: code, name: "Air")
                }
            }
            #expect(try await test.store.pairings().laptops.isEmpty)
            await test.tearDown()
        }

        // MARK: In the app

        @Test func theAppsControllerDoesNothingWhileTheSettingIsOff() async throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("remote-mac-\(UUID().uuidString)")
            let suite = "remote-mac-controller-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let keychain = RemoteMacTestKeychain(key: nil)
            let asked = RemoteMacTestSwitch()
            let controller = RemoteMacController(
                defaults: defaults, pairingsFile: folder.appendingPathComponent("pairings.json"), keychain: keychain,
                rules: RemoteMacAddressRules(allowsLoopback: false), clock: ContinuousClock(),
                registry: MobileHostConnectionRegistry(), catalog: SurfaceCatalog(),
                notificationCenter: NotificationCenter(), notices: RemoteMacNotices(alerts: RemoteMacTestAlerts()),
                isBanned: { false }, allowsConnecting: { true },
                profile: {
                    asked.turnOn()
                    return RemoteMacTestHost.profile
                },
                whenWindowsAreRestored: {}, handleLayout: { _ in nil }
            )
            await controller.start(whenHostIsReady: {})
            #expect(controller.host.state == .stopped)
            #expect(controller.host.keyError == nil)
            controller.hosts.connectRestoredHosts()
            #expect(controller.hosts.entries.isEmpty)
            #expect(keychain.reads == 0)
            #expect(!asked.isOn)
            #expect(!FileManager.default.fileExists(atPath: folder.path))
            await controller.stop()
        }

        /// Until the windows are back, a laptop would get a list with only some of the workspaces.
        @Test func theHostWaitsForTheRestoreAndTheLaptopsSideDoesNot() async throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("remote-mac-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let suite = "remote-mac-controller-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            RemoteMacPreferences(defaults: defaults).allowsConnections = true
            let file = folder.appendingPathComponent("pairings.json")
            let studio = PairedHost(
                id: MobileHostAuthorizationTests.newMacID(), profile: RemoteMacTestHost.profile,
                address: RemoteMacAddress(host: "studio.local", port: 5000), pairedAt: Date()
            )
            try await PairedMacStore(fileURL: file).add(studio)
            // The last step before the host listens. It fails, so this test opens no port on the network.
            let keychain = RemoteMacTestKeychain(key: nil)
            keychain.fail(with: .unavailable(errSecInteractionNotAllowed))
            let controller = RemoteMacController(
                defaults: defaults, pairingsFile: file, keychain: keychain,
                rules: RemoteMacAddressRules(allowsLoopback: false), clock: ContinuousClock(),
                registry: MobileHostConnectionRegistry(), catalog: SurfaceCatalog(),
                notificationCenter: NotificationCenter(), notices: RemoteMacNotices(alerts: RemoteMacTestAlerts()),
                isBanned: { false }, allowsConnecting: { true }, profile: { RemoteMacTestHost.profile },
                whenWindowsAreRestored: {}, handleLayout: { _ in nil }
            )
            let gate = StartupRestoreGate()
            let (asked, ask) = AsyncStream<Void>.makeStream()
            let starting = Task {
                await controller.start(whenHostIsReady: {
                    ask.yield()
                    await gate.wait()
                })
            }
            for await _ in asked { break }
            #expect(controller.hosts.entries.map(\.id) == [studio.id])
            // Not even when the user turns the setting on now.
            await controller.host.setAllowsConnections(true)
            #expect(keychain.reads == 0)
            #expect(controller.host.keyError == nil)

            gate.open()
            await starting.value
            #expect(keychain.reads == 1)
            #expect(controller.host.keyError == .unavailable(errSecInteractionNotAllowed))
            await controller.stop()
        }

        /// Before the app exits, it ends agents, and their workspaces close.
        @Test func nothingThatClosesWhileTheAppQuitsReachesALaptop() async throws {
            // Events go to the connections in the shared registry.
            let test = RemoteMacTestHost(registry: .shared)
            await test.listen()
            let laptop = try await test.pairedLaptop()
            let client = try await test.connect(laptop)
            #expect(try await client.subscribe(to: "workspace.updated").errorCode == nil)
            MobileHostService.emitEvent(topic: "workspace.updated", payload: ["mark": "open"])
            try await client.waitForEvent(marked: "open")

            test.host.setQuitting(true)
            MobileHostService.emitEvent(topic: "workspace.updated", payload: ["mark": "quitting"])
            #expect(await client.messagesUntilEnd() != nil)
            #expect(!client.hasEvent(marked: "quitting"))
            await test.wait { test.host.state == .stopped }
            await #expect(throws: RemoteMacConnectionError.unreachable) { try await test.connect(laptop) }

            // The user or another app can stop the quit.
            test.host.setQuitting(false)
            await test.wait { test.host.state == .listening(port: test.preferences.port) }
            #expect(try await test.connect(laptop).isAnswered())
            await test.tearDown()
        }

        @Test func aStoppedQuitDoesNotStartAHostThatIsNotReady() async {
            let test = RemoteMacTestHost()
            test.preferences.allowsConnections = true
            test.host.setQuitting(true)
            test.host.setQuitting(false)
            #expect(test.keychain.reads == 0)
            // A quit that was stopped before the start doesn't keep the host from listening.
            await test.listen()
            await test.tearDown()
        }

        @Test func pairingsFileIsPerAppAndNeverTheUsersInTests() {
            let support = URL(fileURLWithPath: "/support")
            func path(_ bundleID: String?) -> String {
                AppDelegate.remoteMacPairingsFile(
                    bundleIdentifier: bundleID, appSupportDirectory: support, isRunningUnderAutomatedTests: false
                ).path
            }
            #expect(path("com.devondragon.dmux") == "/support/cmux/remote-macs-com.devondragon.dmux/pairings.json")
            #expect(path("a b/c") == "/support/cmux/remote-macs-a_b_c/pairings.json")
            #expect(path(" ") == path("com.cmuxterm.app"))
            #expect(path(nil) == path(" "))
            #expect(AppDelegate.remoteMacPairingsFile().path.hasPrefix(FileManager.default.temporaryDirectory.path))
        }

        #if DEBUG
        /// The other half, that release builds refuse it, is checked by hand.
        @Test func onlyDebugBuildsAllowAHostOnThisMac() {
            #expect(AppDelegate.allowsRemoteMacOnLoopback)
        }
        #endif
    }
}
