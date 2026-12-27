import CmuxIrohTransport
import CmuxRemoteMac
import CmuxSettings
import CmuxSurfaceCatalogModel
import CmuxTerminalSizing
import Foundation
import Observation

/// Fork: the Macs that this one paired with, and the links that mirror their workspaces.
///
/// Nothing connects until the user chooses a host, or a restored pane needs one. From then on a link
/// reconnects by itself until it is told that trying again can't help, or the user disconnects it.
@MainActor
@Observable
final class RemoteMacHosts: PairedMacPaneOwner, RemoteMacHostList {
    /// A paired host as the user sees it.
    struct Entry: Identifiable, Equatable {
        let host: PairedHost
        let phase: DeviceLink.Phase
        /// Why there is no connection, for as long as this Mac wants one.
        let failure: String?
        /// The host's workspaces as last seen. They can be opened only while connected.
        let workspaces: [SurfaceRemoteWorkspace]
        /// How many terminals each workspace has, by its ID.
        var terminalCounts: [String: Int] = [:]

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
        /// This Mac is still telling a host that it was removed.
        case removalInProgress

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
            case .removalInProgress:
                String(
                    localized: "remoteMac.error.removalInProgress",
                    defaultValue: "A pairing is still being removed. Wait a few seconds, then pair again with a new code."
                )
            }
        }
    }

    private struct Link {
        let provider: DeviceSurfaceProvider
        let runtime: DeviceLinkRuntime
    }

    private(set) var entries: [Entry] = []
    /// Whether the pairings file is there but can't be used. ``entries`` then stays as last read.
    private(set) var pairingsAreUnreadable = false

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
    /// Hosts that only the user may connect to again.
    @ObservationIgnored private var disconnected: Set<RemoteMacID> = []
    /// Hosts that must not be connected again, because their pairing is about to go.
    @ObservationIgnored private var removals: Set<RemoteMacID> = []
    /// Every removal since the start, so that pairing notices one that began in the meantime.
    @ObservationIgnored private var startedRemovals: [RemoteMacID] = []
    /// Until the first read, nobody knows whether a restored pane's host is still paired.
    @ObservationIgnored private var hasReadHosts = false
    /// A look at the restored panes that hasn't begun, so many restored workspaces need only one.
    @ObservationIgnored private var restoredPanesCheck: Task<Void, Never>?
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

    /// Reads the pairings, and connects to the hosts whose panes are restored, now or later.
    func start() async {
        guard watches.isEmpty else { return }
        catalog.pairedMacs = self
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
        // Session restore may have been faster.
        connectRestoredHosts()
    }

    /// Ends every link. Mirrored panes stay open with their last output.
    func stop() {
        for watch in watches { watch.cancel() }
        watches = []
        restoredPanesCheck?.cancel()
        restoredPanesCheck = nil
        if catalog.pairedMacs === self { catalog.pairedMacs = nil }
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
        // Which host answers isn't known before the code is used, so any removal has to end first.
        guard removals.isEmpty else { throw Failure.removalInProgress }
        let earlierRemovals = startedRemovals.count
        // The host saves the pairing first, so find out before that whether this Mac can.
        await readHosts()
        if pairingsAreUnreadable { throw PairedMacStoreError.unreadable }
        let dialer = makeDialer(try await keys.identity())
        let host = try await dialer.pair(at: address, code: code, name: await name())
        guard !startedRemovals[earlierRemovals...].contains(host.id) else {
            try? await dialer.unpair(from: host)
            throw Failure.removalInProgress
        }
        do {
            try await store.add(host)
        } catch {
            // The host lists this Mac now. An older pairing with the same key still works, so it stays.
            if !hosts.contains(where: { $0.id == host.id }) { try? await dialer.unpair(from: host) }
            throw error
        }
        await readHosts()
        reconnect(to: host)
        return host
    }

    /// Makes the link use a pairing that was just saved.
    private func reconnect(to host: PairedHost) {
        disconnected.remove(host.id)
        guard let link = links[host.id] else { return connect(host.id) }
        guard link.provider.instance == host.deviceInstance, let record = try? host.directoryRecord() else {
            // The host has another instance tag now, so the panes of the old one can't be matched to it.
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
    /// - Throws: `PairedMacStoreError` when the removal couldn't be saved, because the file can't be
    ///   read or written. The host is gone from ``entries`` and can't be dialed anyway, but it may
    ///   come back after the app restarts.
    func remove(_ id: RemoteMacID) async throws -> Removal {
        guard let host = hosts.first(where: { $0.id == id }) else { return .removedOnBoth }
        removals.insert(id)
        startedRemovals.append(id)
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
            hosts.removeAll { $0.id == id }
            await readHosts()
            throw error
        }
        await readHosts()
        return removal
    }

    /// Closes the panes that show a host's terminals, and the workspaces that this leaves empty.
    private func closePanes(of machine: SurfaceMachineID) {
        var panes = catalog.projections.union(catalog.pendingRestoredProjections.projections)
            .filter { $0.resource.machine == machine }
            .map { (panelID: $0.panelID, workspaceID: $0.workspaceID) }
        // Panes whose terminal the host was still creating aren't in the catalog yet.
        let workspaces = AppDelegate.shared?.liveWorkspaceIdentityTabManagers().flatMap(\.tabs) ?? []
        panes += workspaces.flatMap { workspace in
            workspace.cloudPendingCreations.values.filter { $0.machine == machine }.map { ($0.panelID, workspace.id) }
        }
        for pane in panes {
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
        disconnected.remove(id)
        if let provider = links[id]?.provider {
            if provider.record.isPaused { setPaused(false, provider) }
            provider.link.refresh()
        } else {
            keyFailures[id] = nil
            openings[id] = Task { [weak self] in await self?.openLink(to: id) }
        }
        show()
    }

    /// Ends the link until the user connects again, here or with Retry in a pane.
    ///
    /// Mirrored panes stay open with their last output.
    func disconnect(_ id: RemoteMacID) {
        disconnected.insert(id)
        openings.removeValue(forKey: id)?.cancel()
        keyFailures[id] = nil
        // Stopping the link alone wouldn't last. Whoever refreshes all machines would start it again.
        if let provider = links[id]?.provider { setPaused(true, provider) }
        show()
    }

    private func setPaused(_ isPaused: Bool, _ provider: DeviceSurfaceProvider) {
        var record = provider.record
        record.isPaused = isPaused
        provider.update(record: record)
    }

    /// Connects to the hosts whose restored panes wait for them, unless the user disconnected one.
    ///
    /// The catalog asks for it whenever it restores panes. Without panes of a paired Mac it does
    /// nothing at all, so it reads no file and asks for no key.
    func connectRestoredHosts() {
        guard restoredPanesCheck == nil, !restoredMachines.isEmpty else { return }
        restoredPanesCheck = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            restoredPanesCheck = nil
            // This also tells the panes of hosts that aren't paired any more.
            await readHosts()
            // The app may have stopped in the meantime.
            guard !watches.isEmpty else { return }
            let machines = restoredMachines
            for host in hosts where machines.contains(.device(host.deviceInstance)) {
                // After a failure with the key, only the user tries again. macOS may have shown a prompt.
                guard links[host.id] == nil, keyFailures[host.id] == nil, !disconnected.contains(host.id) else { continue }
                connect(host.id)
            }
        }
    }

    private var restoredMachines: Set<SurfaceMachineID> {
        catalog.pendingRestoredProjections.machineIDs.filter { $0.pairedHostID != nil }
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
        disconnected.remove(id)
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

    // MARK: Panes

    func panesWereRestored() {
        connectRestoredHosts()
    }

    func retry(_ machine: SurfaceMachineID, in status: DeviceTerminalAttachmentStatus) -> Bool {
        guard let id = machine.pairedHostID else { return false }
        Task {
            if !hosts.contains(where: { $0.id == id }) { await readHosts() }
            if entry(for: machine) != nil {
                connect(id)
            } else {
                // The catalog may not know this pane any more, so it is told directly.
                status.setBlockedReason(reasonWithoutLink(to: machine))
            }
        }
        return true
    }

    /// Tells the restored panes that aren't filled in yet how it goes. Filled ones hear from the link.
    private func showInWaitingPanes() {
        guard hasReadHosts else { return }
        for pane in catalog.projections.union(catalog.pendingRestoredProjections.projections) {
            let machine = pane.resource.machine
            guard let id = machine.pairedHostID else { continue }
            let provider = links[id]?.provider
            guard provider?.sessions[pane.panelID] == nil,
                  let status = Workspace.liveWorkspace(id: pane.workspaceID)?.terminalPanel(for: pane.panelID)?
                      .deviceAttachment else { continue }
            if let provider, provider.machine == machine {
                if provider.showWhyItWaits(pane, in: status) { continue }
            } else {
                let reason = reasonWithoutLink(to: machine)
                status.setBlockedReason(reason)
                if reason != nil { continue }
            }
            let isConnecting = if case .connecting = entry(for: machine)?.phase { true } else { false }
            status.update(connected: false, connecting: isConnecting)
        }
    }

    private func entry(for machine: SurfaceMachineID) -> Entry? {
        entries.first { machine == .device($0.host.deviceInstance) }
    }

    /// Why the panes of a machine without a link stay empty, or nil when there may be a link soon.
    private func reasonWithoutLink(to machine: SurfaceMachineID) -> String? {
        guard let entry = entry(for: machine) else {
            return pairingsAreUnreadable
                ? DeviceLinkFailure.classify(PairedMacStoreError.unreadable, hostName: "").message
                : String(
                    localized: "remoteMac.error.paneNotPaired",
                    defaultValue: "This Mac is no longer paired with the Mac of this terminal. Pair again with File > Connect to Remote dmux Host."
                )
        }
        // Without a link, only the key can be in the way.
        guard case let .blocked(failure) = entry.phase else { return nil }
        return failure.message
    }

    // MARK: The list

    /// Reads the pairings again. While the file can't be read, the list stays as it was.
    func readHosts() async {
        do {
            hosts = try await store.pairings().hosts
            if pairingsAreUnreadable { pairingsAreUnreadable = false }
        } catch {
            if !pairingsAreUnreadable { pairingsAreUnreadable = true }
        }
        hasReadHosts = true
        show()
    }

    private func show() {
        let new = hosts.map(entry)
        // Asked for every change in a mirrored workspace, so it must not announce a change when there is none.
        if new != entries { entries = new }
        showInWaitingPanes()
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
            workspaces: provider.info.remoteWorkspaces ?? [],
            terminalCounts: provider.terminalWorkspaceIDs.values.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        )
    }
}
