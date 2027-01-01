import CmuxRemoteMac
import CryptoKit
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

extension MobileHostAuthorizationTests {
    /// Both sides as the app puts them together, over this Mac's real local network, Tailscale and power.
    ///
    /// macOS can ask for access to the local network, and a real laptop can see the host for a moment. So this runs
    /// only on request, with `TEST_RUNNER_REMOTE_MAC_LOCAL_NETWORK_TEST=1`, on a Mac that is on power.
    @MainActor
    @Suite(
        .serialized, .exclusiveAppContext, .timeLimit(.minutes(1)),
        .enabled(if: ProcessInfo.processInfo.environment["REMOTE_MAC_LOCAL_NETWORK_TEST"] == "1")
    )
    struct RemoteMacLocalNetworkTests {
        private let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("remote-mac-network-\(UUID().uuidString)", isDirectory: true)

        private func controller(_ name: String, makeFinder: RemoteMacHosts.MakeFinder? = nil) throws -> RemoteMacController {
            let suite = "remote-mac-network-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            return RemoteMacController(
                defaults: defaults, pairingsFile: folder.appendingPathComponent("\(name).json"),
                keychain: RemoteMacTestKeychain(key: P256.Signing.PrivateKey().rawRepresentation, showsPrompt: false),
                rules: RemoteMacAddressRules(allowsLoopback: false), clock: ContinuousClock(),
                registry: MobileHostConnectionRegistry(), catalog: .shared, notificationCenter: NotificationCenter(),
                notices: RemoteMacNotices(alerts: RemoteMacTestAlerts()), isBanned: { false }, allowsConnecting: { true },
                profile: { RemoteMacProfile(name: name, instanceTag: "network-test") }, makeFinder: makeFinder,
                whenWindowsAreRestored: {}, handleLayout: { _ in nil }
            )
        }

        private func sleepIsPrevented() throws -> Bool {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["-g", "assertions"]
            process.standardOutput = output
            try process.run()
            let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return text.contains("PreventUserIdleSystemSleep named: \"Staying awake for paired Macs\"")
        }

        private func eventually(_ condition: () throws -> Bool) async throws {
            while try !condition() { try await Task.sleep(for: .milliseconds(100)) }
        }

        @Test func aRealHostIsFoundPairedAndKeptAwake() async throws {
            let host = try controller("dmux test host").host
            await host.start()
            await host.setPort(UInt16.random(in: 30_000..<47_000))
            await host.setAllowsConnections(true)
            try await eventually { host.state == .listening(port: host.port) }

            #expect(try !sleepIsPrevented())
            host.setKeepsAwake(true)
            try await eventually { try sleepIsPrevented() }

            let laptop = try controller("dmux test laptop") { identify in
                RemoteMacFinder(tailscaleStatus: { nil }, identify: identify)
            }.hosts
            await laptop.start()
            let model = RemoteMacConnectModel(hosts: laptop)
            let code = try await host.startPairing()
            model.startPairing()
            try await eventually { model.pairing?.selectedHost?.name == "dmux test host" }
            #expect(model.pairing?.selectedHost?.source == .localNetwork)
            #expect(model.pairing?.selectedHost?.showsCode == true)
            #expect(model.pairing?.findings.isLocalNetworkDenied == false)
            model.pairing?.code = code.display
            await model.pair()?.value
            #expect(model.pairing?.problem == nil)
            #expect(laptop.entries.map(\.host.profile.name) == ["dmux test host"])

            laptop.stop()
            await host.setAllowsConnections(false)
            try await eventually { try !sleepIsPrevented() }
            await host.stop()
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
