import AppKit
import CmuxCloud
import CmuxRemoteMac
import CmuxSurfaceCatalogModel
import CmuxTerminal
import CryptoKit
import Foundation
import Observation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// A laptop with its own file, keychain and policy. It is in the same app as the hosts, so it
/// mirrors their workspaces into the same window.
@MainActor
final class RemoteMacTestLaptop {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("remote-mac-laptop-\(UUID().uuidString)", isDirectory: true)
    let identity: RemoteMacIdentity
    let keychain: RemoteMacTestKeychain
    let store: PairedMacStore
    let resolver = RemoteMacTestResolver()
    let ban = RemoteMacTestSwitch()
    /// Where pairing asks for this Mac's name, which is its last step before the dial.
    let nameGate = RemoteMacTestGate()
    /// Only this laptop hears about policy changes posted here.
    let center = NotificationCenter()
    let catalog = SurfaceCatalog.shared
    /// Opens when this laptop's windows are back. A test that restores them closes it before ``restart()``.
    var restoreGate = StartupRestoreGate()
    private(set) var hosts: RemoteMacHosts!
    private(set) var notices: RemoteMacNotices!
    let alerts = RemoteMacTestAlerts()
    let windows = RemoteMacTestWindows()
    let savedGroups = RemoteMacTestSavedGroups()
    /// The time that a script's new workspace may take. It stands still unless a test moves it.
    let clock = CloudReadManualClock()
    private let dialer: (any RemoteMacDialing)?
    /// Searches for hosts. Without it, none are found.
    private let makeFinder: RemoteMacHosts.MakeFinder?

    /// - Parameter dialer: Used in place of the real one.
    init(
        showsKeychainPrompt: Bool = false, dialer: (any RemoteMacDialing)? = nil,
        makeFinder: RemoteMacHosts.MakeFinder? = nil
    ) {
        self.makeFinder = makeFinder
        let key = P256.Signing.PrivateKey()
        identity = RemoteMacIdentity(privateKey: key)
        keychain = RemoteMacTestKeychain(key: key.rawRepresentation, showsPrompt: showsKeychainPrompt)
        store = PairedMacStore(fileURL: folder.appendingPathComponent("pairings.json"))
        self.dialer = dialer
        notices = RemoteMacNotices(alerts: alerts)
        restoreGate.open()
        hosts = makeHosts()
    }

    /// Starts over with what is saved, as after a restart of the app.
    func restart() async {
        hosts.stop()
        hosts = makeHosts()
        await hosts.start()
    }

    private func makeHosts() -> RemoteMacHosts {
        let isAllowed: @Sendable () -> Bool = { [ban] in !ban.isOn }
        return RemoteMacHosts(
            store: store, keys: RemoteMacKeyStore(keychain: keychain), catalog: catalog,
            notificationCenter: center, notices: notices, isAllowed: isAllowed,
            name: { [nameGate] in
                await nameGate.pass()
                return "Air"
            },
            windows: windows,
            whenWindowsAreRestored: { [restoreGate] in await restoreGate.wait() },
            clock: clock,
            savedGroups: { [savedGroups] in savedGroups.controller },
            makeFinder: makeFinder,
            makeDialer: { [resolver, dialer] in
                dialer ?? RemoteMacDialer(
                    identity: $0, rules: RemoteMacAddressRules(allowsLoopback: true), resolver: resolver,
                    isAllowed: isAllowed
                )
            }
        )
    }

    /// Pairs with a host without a code, and doesn't connect.
    ///
    /// - Parameter profile: What the host said when it paired. Its current profile by default.
    @discardableResult
    func addPairing(
        with host: RemoteMacTestHost, at name: String = "studio.local", profile: RemoteMacProfile? = nil
    ) async throws -> RemoteMacID {
        try await host.store.add(PairedLaptop(id: identity.id, name: "Air", pairedAt: Date()))
        try await store.add(PairedHost(
            id: host.identity.id, profile: profile ?? host.profile,
            address: RemoteMacAddress(host: name, port: host.preferences.port), pairedAt: Date()
        ))
        await wait { self.entry(host.identity.id) != nil }
        return host.identity.id
    }

    func connect(_ id: RemoteMacID) async {
        hosts.connect(id)
        await wait { self.entry(id)?.phase == .connected }
    }

    func entry(_ id: RemoteMacID) -> RemoteMacHosts.Entry? {
        hosts.entries.first { $0.id == id }
    }

    /// The error that a link gave up with.
    func waitUntilBlocked(_ id: RemoteMacID) async -> DeviceLinkFailure? {
        await wait { if case .blocked = self.entry(id)?.phase { true } else { false } }
        guard case let .blocked(failure) = entry(id)?.phase else { return nil }
        return failure
    }

    func machine(_ host: RemoteMacTestHost) -> SurfaceMachineID {
        .device(SurfaceDeviceInstanceID(deviceID: host.identity.id.hex, tag: host.profile.instanceTag))
    }

    func provider(_ host: RemoteMacTestHost) -> DeviceSurfaceProvider? {
        catalog.provider(for: machine(host)) as? DeviceSurfaceProvider
    }

    /// Opens a workspace from the list, and waits until its only terminal shows the host's.
    ///
    /// - Returns: The new workspace here, and its terminal.
    func open(_ workspace: Workspace, on host: RemoteMacTestHost) async throws -> (workspace: Workspace, panel: TerminalPanel) {
        let id = host.identity.id
        await wait { self.entry(id)?.workspaces.contains { $0.id == workspace.id.uuidString } == true }
        let before = panes(of: host)
        try await hosts.open(workspaceID: workspace.id.uuidString, on: id, focus: false)
        let new = try #require(panes(of: host).subtracting(before).first)
        let mirror = try #require(Workspace.liveWorkspace(id: new.workspaceID))
        let panel = try #require(mirror.terminalPanel(for: new.panelID))
        await wait { panel.deviceAttachment?.isConnected == true }
        return (mirror, panel)
    }

    func panes(of host: RemoteMacTestHost) -> Set<SurfaceProjection> {
        catalog.projections.filter { $0.resource.machine == machine(host) }
    }

    /// Types into a mirrored terminal.
    func type(_ text: String, into panel: TerminalPanel, of host: RemoteMacTestHost) throws {
        // As the terminal does it: first it says that there is input, and then it sends it.
        panel.onManualMirrorExplicitInput?()
        try #require(provider(host)?.sessions[panel.id]).inputRouter.enqueue(.bytes(Data(text.utf8)))
    }

    /// Waits for something that the app publishes, for 20 seconds at most.
    ///
    /// What a terminal shows isn't published. It changes only when Ghostty has work to do, which
    /// sends a notification.
    func wait(sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool) async {
        let (changes, change) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let ticks = GhosttyApp.tickNotificationDemand.retain()
        let observers = [Notification.Name.ghosttyDidTick, SurfaceCatalog.didChangeNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil) { _ in change.yield() }
        }
        let timer = Task {
            try await Task.sleep(for: .seconds(20))
            change.finish()
        }
        defer {
            timer.cancel()
            ticks.release()
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }
        while !condition() {
            withObservationTracking { _ = condition() } onChange: { change.yield() }
            var isInTime = false
            for await _ in changes {
                isInTime = true
                break
            }
            guard isInTime else {
                Issue.record("The laptop didn't get there: \(hosts.entries.map(\.phase))", sourceLocation: sourceLocation)
                return
            }
        }
    }

    /// Ends the links, and closes the workspaces that mirrored something.
    func tearDown() {
        for provider in hosts.entries.compactMap({ catalog.provider(for: .device($0.host.deviceInstance)) }) {
            for pane in catalog.projections where pane.resource.machine == provider.machine {
                guard let workspace = Workspace.liveWorkspace(id: pane.workspaceID) else { continue }
                workspace.owningTabManager?.closeWorkspace(workspace, recordHistory: false)
            }
        }
        hosts.stop()
        savedGroups.tearDown()
        try? FileManager.default.removeItem(at: folder)
    }
}
