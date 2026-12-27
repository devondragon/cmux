import CmuxIrohTransport
import CmuxRemoteMac
import CmuxSettings
import CmuxSurfaceCatalogModel
import CmuxTerminalSizing
import Foundation
import Observation

/// Fork: the Macs that this one paired with, and the links that mirror their workspaces.
///
/// Nothing connects until the user chooses a host, or ``connectRestoredHosts()`` finds panes that
/// were open before a restart. From then on a link reconnects by itself until it is told that
/// trying again can't help.
@MainActor
@Observable
final class RemoteMacHosts {
    /// A paired host as the user sees it.
    struct Entry: Identifiable, Equatable {
        let host: PairedHost
        let phase: DeviceLink.Phase
        /// Why there is no connection, for as long as this Mac wants one.
        let failure: String?
        /// The host's workspaces as last seen. They can be opened only while connected.
        let workspaces: [SurfaceRemoteWorkspace]

        var id: RemoteMacID { host.id }
    }

    /// Whether the host knows that the pairing is gone.
    enum Removal: Equatable {
        case removedOnBoth
        /// The host couldn't be asked, so its list still has this Mac.
        case hostStillListsThisMac
    }

    /// What can be wrong besides the connection itself.
    enum Failure: Error, Equatable, LocalizedError {
        case invalidAddress
        /// The host closed the workspace in the meantime.
        case workspaceNotFound
        /// The Mac with this name is paired already, but its key was another one.
        case pairedWithAnotherKey(name: String)

        var errorDescription: String? {
            switch self {
            case .invalidAddress:
                String(
                    localized: "remoteMac.error.invalidAddress",
                    defaultValue: "Enter a host name or an IP address, such as studio.local."
                )
            case .workspaceNotFound:
                String(
                    localized: "remoteMac.error.workspaceNotFound",
                    defaultValue: "This workspace is no longer open on the other Mac."
                )
            case let .pairedWithAnotherKey(name):
                String(format: String(
                    localized: "remoteMac.error.pairedWithAnotherKey",
                    defaultValue: "%@ is paired already, but its key has changed. Remove the old pairing first, then pair again with a new code."
                ), name)
            }
        }
    }

    private struct Link {
        let provider: DeviceSurfaceProvider
        let runtime: DeviceLinkRuntime
    }

    private(set) var entries: [Entry] = []

    private let store: PairedMacStore
    private let keys: RemoteMacKeyStore
    private let catalog: SurfaceCatalog
    private let notificationCenter: NotificationCenter
    private let isAllowed: @Sendable () -> Bool
    private let name: @Sendable () async -> String
    private let makeDialer: @Sendable (RemoteMacIdentity) -> RemoteMacDialer

    @ObservationIgnored private var hosts: [PairedHost] = []
    @ObservationIgnored private var links: [RemoteMacID: Link] = [:]
    /// Connections that wait for this Mac's key, for which macOS may be showing a prompt.
    @ObservationIgnored private var openings: [RemoteMacID: Task<Void, Never>] = [:]
    /// Why this Mac's key couldn't be used, for hosts that have no link because of it.
    @ObservationIgnored private var keyFailures: [RemoteMacID: DeviceLinkFailure] = [:]
    /// Hosts that must not be connected again, because their pairing is about to go.
    @ObservationIgnored private var removals: Set<RemoteMacID> = []
    @ObservationIgnored private var watches: [Task<Void, Never>] = []

    /// Makes an empty list that does nothing until ``start()``.
    ///
    /// - Parameters:
    ///   - catalog: Where the hosts' workspaces are published. Panes always use the shared one.
    ///   - notificationCenter: Where changes of managed policy are announced.
    ///   - isAllowed: Whether policy allows connecting to other Macs.
    ///   - name: This Mac's name, for the host's list.
    ///   - makeDialer: Makes the dialer, which must ask the same policy.
    init(
        store: PairedMacStore,
        keys: RemoteMacKeyStore,
        catalog: SurfaceCatalog,
        notificationCenter: NotificationCenter,
        isAllowed: @escaping @Sendable () -> Bool,
        name: @escaping @Sendable () async -> String,
        makeDialer: @escaping @Sendable (RemoteMacIdentity) -> RemoteMacDialer
    ) {
        self.store = store
        self.keys = keys
        self.catalog = catalog
        self.notificationCenter = notificationCenter
        self.isAllowed = isAllowed
        self.name = name
        self.makeDialer = makeDialer
    }

    /// Reads the pairings. It connects to nobody.
    func start() async {
        guard watches.isEmpty else { return }
        let policyChanges = ManagedDevicePolicy.changeSignals(notificationCenter: notificationCenter)
        watches = [
            Task { [weak self] in
                for await _ in policyChanges { self?.policyMayHaveChanged() }
            },
            Task { [weak self, store] in
                for await _ in await store.changes() { await self?.readHosts() }
            }
        ]
        await readHosts()
    }

    /// Ends every link. Mirrored panes stay open with their last output.
    func stop() {
        for watch in watches { watch.cancel() }
        watches = []
        for host in hosts { endLink(to: host.id) }
        show()
    }

    // MARK: Pairing

    /// Pairs with the host that shows a code, and connects to it.
    ///
    /// Pairing again with the same host replaces its entry.
    ///
    /// - Throws: ``Failure``, `RemoteMacConnectionError`, `RemoteMacKeyError` or `PairedMacStoreError`.
    ///   ``DeviceLinkFailure/remoteMac(_:hostName:isPairedMac:)`` has the words for the last three.
    func pair(address typedAddress: String, code typedCode: String) async throws -> PairedHost {
        guard let address = RemoteMacAddress(typed: typedAddress) else { throw Failure.invalidAddress }
        // One message for every bad code, whoever notices it.
        guard let code = PairingCode(typed: typedCode) else { throw RemoteMacConnectionError.codeNotAccepted }
        // The host saves the pairing first, so find out before that whether this Mac can.
        _ = try await store.pairings()
        let dialer = makeDialer(try await keys.identity())
        let host = try await dialer.pair(at: address, code: code, name: await name())
        let old = try await store.pairings().hosts.first { $0.id != host.id && $0.deviceInstance == host.deviceInstance }
        if let old {
            // Panes and links go by the device, so both at once would mix them up. Replacing the old
            // key without asking would be the "continue anyway" that this app doesn't offer.
            try? await dialer.unpair(from: host)
            throw Failure.pairedWithAnotherKey(name: old.profile.name)
        }
        try await store.add(host)
        await readHosts()
        reconnect(to: host)
        return host
    }

    /// Makes the link use a pairing that was just saved.
    private func reconnect(to host: PairedHost) {
        guard let link = links[host.id] else { return connect(host.id) }
        guard link.provider.instance == host.deviceInstance, let record = try? host.directoryRecord() else {
            // The panes of the old device can't be matched to the new one.
            endLink(to: host.id)
            return connect(host.id)
        }
        link.provider.update(record: record)
        restart(link)
    }

    /// Changes where to reach a host. A connection that works stays as it is.
    func setAddress(_ typed: String, for id: RemoteMacID) async throws {
        guard let address = RemoteMacAddress(typed: typed) else { throw Failure.invalidAddress }
        try await store.setAddress(address, forHost: id)
        await readHosts()
        guard let link = links[id] else { return }
        switch link.provider.link.phase {
        case .idle, .connected: break
        case .connecting, .waiting, .blocked: restart(link)
        }
    }

    /// Ends the link, closes this host's panes here, and removes the pairing on both Macs.
    ///
    /// The host's workspaces stay open there. The pairing is removed here even when the host can't
    /// be asked, which takes some seconds to find out.
    ///
    /// - Throws: `PairedMacStoreError` when the removal couldn't be saved. The host is gone from the
    ///   list anyway, but may come back after the app restarts.
    func remove(_ id: RemoteMacID) async throws -> Removal {
        guard let host = hosts.first(where: { $0.id == id }) else { return .removedOnBoth }
        removals.insert(id)
        defer { removals.remove(id) }
        // The link has to end first. On a live one, closing a pane closes its terminal on the host.
        links[id]?.provider.stop()
        closePanes(of: .device(host.deviceInstance))
        endLink(to: id)
        show()

        var removal = Removal.hostStillListsThisMac
        do {
            try await makeDialer(try await keys.identity()).unpair(from: host)
            removal = .removedOnBoth
        } catch {
            // The caller tells the user. The pairing goes either way.
        }
        do {
            try await store.removeHost(id)
        } catch {
            await readHosts()
            throw error
        }
        await readHosts()
        return removal
    }

    /// Closes the panes that show a host's terminals, and the workspaces that this leaves empty.
    private func closePanes(of machine: SurfaceMachineID) {
        let shown = catalog.projections.union(catalog.pendingRestoredProjections.projections)
        for pane in shown where pane.resource.machine == machine {
            if DockSplitStore.liveStore(containingPanel: pane.panelID) != nil {
                SurfacePaneFactory.close(panelID: pane.panelID, in: pane.workspaceID)
            } else {
                SurfacePaneFactory.closeExited(panelID: pane.panelID, in: pane.workspaceID)
            }
        }
    }

    // MARK: Links

    /// Connects to a host, or tries again now if it isn't connected.
    ///
    /// This can wait for as long as macOS shows a keychain prompt. ``entries`` says how it goes.
    func connect(_ id: RemoteMacID) {
        guard hosts.contains(where: { $0.id == id }), !removals.contains(id), openings[id] == nil else { return }
        if let link = links[id] {
            link.provider.link.refresh()
        } else {
            keyFailures[id] = nil
            openings[id] = Task { [weak self] in await self?.openLink(to: id) }
        }
        show()
    }

    /// Ends the link until the user connects again. Mirrored panes stay open with their last output.
    func disconnect(_ id: RemoteMacID) {
        openings.removeValue(forKey: id)?.cancel()
        keyFailures[id] = nil
        links[id]?.provider.link.stop()
        show()
    }

    /// Connects to the hosts whose panes were open before a restart.
    ///
    /// Call it once session restore has recorded those panes. Without any it does nothing at all, so
    /// it reads no file and asks for no key.
    func connectRestoredHosts() {
        let machines = catalog.pendingRestoredProjections.machineIDs.filter(\.isDevice)
        guard !machines.isEmpty else { return }
        Task {
            await readHosts()
            for host in hosts where links[host.id] == nil && machines.contains(.device(host.deviceInstance)) {
                connect(host.id)
            }
        }
    }

    /// Opens one of a host's workspaces as a new workspace here.
    func open(workspaceID: String, on id: RemoteMacID, focus: Bool) async throws {
        guard let provider = links[id]?.provider, provider.link.isConnected else { throw DeviceLinkError.notConnected }
        guard let workspace = provider.info.remoteWorkspaces?.first(where: { $0.id == workspaceID }) else {
            throw Failure.workspaceNotFound
        }
        _ = try await TerminalController.openExistingRemoteWorkspace(
            workspace, machine: provider.machine, provider: provider, catalog: catalog, focus: focus
        )
    }

    /// Makes the link once the keychain gives out the key.
    private func openLink(to id: RemoteMacID) async {
        do {
            let identity = try await keys.identity()
            guard !Task.isCancelled else { return }
            openings[id] = nil
            guard let host = hosts.first(where: { $0.id == id }) else { return }
            try addLink(to: host, identity: identity)
        } catch {
            guard !Task.isCancelled else { return }
            openings[id] = nil
            // Only the key can fail here, and that message names no host.
            keyFailures[id] = DeviceLinkFailure.classify(error, hostName: "")
        }
        show()
    }

    private func addLink(to host: PairedHost, identity: RemoteMacIdentity) throws {
        let record = try host.directoryRecord()
        let runtime = DeviceLinkRuntime(
            provingTransport: CmxConnectivityDeferredTransportFactory(
                provider: RemoteMacTransportProvider(id: host.id, store: store, dialer: makeDialer(identity))
            ),
            routeSelector: DeviceRouteSelector(allowsIroh: true, allowsLegacyTailscale: false)
        )
        let link = DeviceLink(
            record: record, runtime: runtime, authorization: RemoteMacLinkAuthorization(),
            isAllowed: { [isAllowed] in isAllowed() }
        )
        let provider = DeviceSurfaceProvider(record: record, link: link, catalog: catalog)
        // The Mac in use sets the size of a terminal. Otherwise the smallest window would.
        provider.preferredSizingPolicy = TerminalSizingPolicy(mode: .latest)
        provider.onPublish = { [weak self] in self?.show() }
        links[host.id] = Link(provider: provider, runtime: runtime)
        catalog.register(provider)
        // The first look at the record is what starts connecting.
        provider.update(record: record)
    }

    /// Drops the connection or the attempt, and dials again.
    private func restart(_ link: Link) {
        link.provider.link.replaceRuntime(link.runtime)
    }

    /// Ends the link and takes the host's workspaces out of the catalog. Its panes stay open.
    private func endLink(to id: RemoteMacID) {
        openings.removeValue(forKey: id)?.cancel()
        keyFailures[id] = nil
        guard let link = links.removeValue(forKey: id) else { return }
        link.provider.onPublish = nil
        link.provider.stop()
        catalog.unregister(machine: link.provider.machine)
    }

    /// Ends every connection that a policy now forbids.
    ///
    /// Each one dials again at once. The dialer asks the policy first, so nothing is sent and the
    /// link stops there with the reason.
    private func policyMayHaveChanged() {
        guard !isAllowed() else { return }
        for link in links.values {
            switch link.provider.link.phase {
            case .idle, .blocked: break
            case .connecting, .connected, .waiting: restart(link)
            }
        }
    }

    // MARK: The list

    /// Reads the pairings again. While the file can't be read, the list stays as it was.
    private func readHosts() async {
        guard let pairings = try? await store.pairings() else { return }
        hosts = pairings.hosts
        show()
    }

    private func show() {
        let new = hosts.map(entry)
        // Asked for every change in a mirrored workspace, so it must not announce a change when there is none.
        if new != entries { entries = new }
    }

    private func entry(for host: PairedHost) -> Entry {
        guard let provider = links[host.id]?.provider else {
            let failure = keyFailures[host.id]
            let waiting: DeviceLink.Phase = openings[host.id] == nil ? .idle : .connecting(attempt: 1)
            return Entry(
                host: host, phase: failure.map { .blocked($0) } ?? waiting, failure: failure?.message, workspaces: []
            )
        }
        return Entry(
            host: host,
            phase: provider.link.phase,
            failure: provider.link.phase == .idle ? nil : provider.link.lastFailure?.message,
            workspaces: provider.info.remoteWorkspaces ?? []
        )
    }
}
