import CmuxIrohTransport
import CmuxRemoteMac
import CmuxSettings
import CmuxSettingsUI
import CmuxSurfaceCatalogModel
import CmuxTerminalSizing
import CmuxWorkspaces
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
        /// Why there is no connection, for as long as this Mac wants one. It stays while the next
        /// attempt is on its way.
        let failure: String?
        /// The host's workspaces as last seen. They can be opened only while connected.
        let workspaces: [SurfaceRemoteWorkspace]
        /// How many terminals each workspace has, by its ID.
        var terminalCounts: [String: Int] = [:]
        /// The group of each workspace that is in one, by the workspace's ID.
        var groups: [String: RemoteMacWorkspaceGroup] = [:]
        /// Whether its pairing is being removed. Nothing else can be done with it then.
        var isRemoving = false
        /// Whether the host doesn't accept this Mac until they pair again.
        var needsPairing = false

        var id: RemoteMacID { host.id }
    }

    /// Whether the host knows that the pairing is gone.
    enum Removal: Equatable {
        case removedOnBoth
        /// The host couldn't be asked, so its list still has this Mac.
        case hostStillListsThisMac
        /// Someone else is removing it already.
        case alreadyRunning
    }

    /// Makes a finder from a closure that asks the Mac at a candidate's address for its key.
    typealias MakeFinder = @Sendable (
        _ identify: @escaping @Sendable (RemoteMacCandidate) async throws -> RemoteMacID
    ) -> RemoteMacFinder

    private struct Link {
        let provider: DeviceSurfaceProvider
        let runtime: DeviceLinkRuntime
    }

    private(set) var entries: [Entry] = []
    /// Whether the pairings file is there but can't be used. ``entries`` then stays as last read.
    private(set) var pairingsAreUnreadable = false
    /// How many pairings a host may have saved that this Mac hasn't saved or taken back yet. A dial that
    /// asks for one counts too.
    private(set) var unsettledPairings = 0

    /// What the user has to know about removals.
    let notices: RemoteMacNotices

    private let store: PairedMacStore
    private let keys: RemoteMacKeyStore
    private let catalog: SurfaceCatalog
    private let notificationCenter: NotificationCenter
    private let isAllowed: @Sendable () -> Bool
    private let name: @Sendable () async -> String
    private let windows: any RemoteMacWindows
    private let whenWindowsAreRestored: @MainActor () async -> Void
    private let clock: any Clock<Duration>
    private let makeDialer: @Sendable (RemoteMacIdentity) -> any RemoteMacDialing
    private let makeFinder: MakeFinder?

    /// Opens workspaces and groups, one after another for each host, and keeps the groups in step.
    let follower: RemoteMacGroupFollower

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
    /// Searches for Macs to pair with, which a policy can end.
    @ObservationIgnored private var searches: [UUID: Task<Void, Never>] = [:]

    /// Makes an empty list that does nothing until ``start()``.
    ///
    /// - Parameters:
    ///   - catalog: Where the hosts' workspaces are published. Panes always use the shared one.
    ///   - notificationCenter: Where changes of managed policy are announced.
    ///   - notices: Tells the user when a host still lists this Mac.
    ///   - isAllowed: Whether policy allows connecting to other Macs.
    ///   - name: This Mac's name, for the host's list.
    ///   - windows: Where workspaces and groups open.
    ///   - whenWindowsAreRestored: Returns once this Mac's windows are back after a start. Until then, nobody
    ///     knows which workspaces of a followed group are open.
    ///   - clock: Limits how long a script waits for a new workspace.
    ///   - savedGroups: Opens the saved copies of followed groups.
    ///   - makeFinder: Makes what searches for hosts. Without it, none are found.
    ///   - makeDialer: Makes the dialer, which must ask the same policy.
    init(
        store: PairedMacStore,
        keys: RemoteMacKeyStore,
        catalog: SurfaceCatalog,
        notificationCenter: NotificationCenter,
        notices: RemoteMacNotices,
        isAllowed: @escaping @Sendable () -> Bool,
        name: @escaping @Sendable () async -> String,
        windows: any RemoteMacWindows,
        whenWindowsAreRestored: @escaping @MainActor () async -> Void,
        clock: any Clock<Duration> = ContinuousClock(),
        savedGroups: @escaping @MainActor () -> SavedWorkspaceGroupController? = {
            AppDelegate.shared?.savedWorkspaceGroupController
        },
        makeFinder: MakeFinder? = nil,
        makeDialer: @escaping @Sendable (RemoteMacIdentity) -> any RemoteMacDialing
    ) {
        self.store = store
        self.keys = keys
        self.catalog = catalog
        self.notificationCenter = notificationCenter
        self.notices = notices
        self.isAllowed = isAllowed
        self.name = name
        self.windows = windows
        self.whenWindowsAreRestored = whenWindowsAreRestored
        self.clock = clock
        self.makeDialer = makeDialer
        self.makeFinder = makeFinder
        follower = RemoteMacGroupFollower(
            catalog: catalog, managers: { AppDelegate.shared?.liveWorkspaceIdentityTabManagers() ?? [] },
            savedGroups: savedGroups, isUserElsewhere: { windows.isUserElsewhere },
            whenWindowsAreRestored: whenWindowsAreRestored
        )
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

    /// Searches for Macs to pair with until the stream has no consumer any more.
    ///
    /// macOS can show a keychain prompt first, once. The stream ends at once without the key, and as soon
    /// as policy forbids connecting.
    func findHosts() -> AsyncStream<RemoteMacFindings> {
        let id = UUID()
        let (results, result) = AsyncStream<RemoteMacFindings>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let search = Task { [keys, isAllowed, makeDialer, makeFinder] in
            defer { result.finish() }
            guard let makeFinder, isAllowed(), let identity = try? await keys.identity() else { return }
            // The prompt can stay for hours, and the search must not begin after its form has closed.
            guard !Task.isCancelled, isAllowed() else { return }
            let dialer = makeDialer(identity)
            for await findings in makeFinder({ try await dialer.identify($0) }).findings() { result.yield(findings) }
        }
        searches[id] = search
        result.onTermination = { [weak self] _ in
            search.cancel()
            Task { @MainActor [weak self] in self?.searches[id] = nil }
        }
        return results
    }

    /// Pairs with the host that shows a code, and connects to it.
    ///
    /// Pairing again with the same host replaces its entry.
    ///
    /// If the task is canceled, or the host's answer gets lost, neither Mac keeps the pairing. The host
    /// is asked to forget it in the background. If it can't be asked, ``notices`` tells the user.
    ///
    /// - Throws: ``Failure``, `RemoteMacConnectionError`, `RemoteMacKeyError`, `PairedMacStoreError`, or
    ///   `CancellationError`.
    ///   ``DeviceLinkFailure/remoteMac(_:hostName:isPairedMac:)`` has the words for the middle three.
    func pair(address typedAddress: String, code typedCode: String) async throws -> PairedHost {
        guard let address = RemoteMacAddress(typed: typedAddress) else { throw Failure.invalidAddress }
        // One message for every bad code, whoever notices it.
        guard let code = PairingCode(typed: typedCode) else { throw RemoteMacConnectionError.codeNotAccepted }
        // Which host answers isn't known before the code is used, so any removal has to end first.
        guard canPair else { throw Failure.removalInProgress }
        // The host saves the pairing first, so find out before that whether this Mac can.
        await readHosts()
        if pairingsAreUnreadable { throw PairedMacStoreError.unreadable }
        // macOS may show a keychain prompt here for hours. An attempt that was canceled meanwhile must not
        // keep the next one waiting, so its place is taken only after that.
        let dialer = makeDialer(try await keys.identity())
        let ownName = await name()
        try Task.checkCancellation()
        guard canPair else { throw Failure.removalInProgress }
        // A removal that is over by now can't end the new pairing. Only the ones from here on count.
        let earlierRemovals = startedRemovals.count
        // Before the dial, because the host can save the pairing before this Mac hears that the dial is done.
        unsettledPairings += 1
        let attempt: RemoteMacPairingAttempt
        do {
            attempt = try await dialer.startPairing(at: address, code: code, name: ownName)
        } catch {
            // The host got no message.
            unsettledPairings -= 1
            throw error
        }
        // The answer matters even after a cancel.
        let answer = await attempt.answer.value
        let wasRemoved = startedRemovals[earlierRemovals...].contains(attempt.host)
        // An older pairing with the same key still works on both Macs, so it stays.
        let isNew = wasRemoved || !hosts.contains { $0.id == attempt.host }
        let host: PairedHost
        switch answer {
        case .refused(let error):
            unsettledPairings -= 1
            try Task.checkCancellation()
            throw error
        case .unknown:
            // Without an answer, the address is all there is to call it.
            undoPairing(with: PairedHost(
                id: attempt.host, profile: RemoteMacProfile(name: address.host, instanceTag: ""), address: address,
                pairedAt: Date()
            ), dialer, if: isNew, isSaved: false)
            try Task.checkCancellation()
            throw RemoteMacConnectionError.unreachable
        case .paired(let paired):
            host = paired
        }
        guard !Task.isCancelled else {
            undoPairing(with: host, dialer, if: isNew)
            throw CancellationError()
        }
        guard !wasRemoved else {
            await undoPairing(with: host, dialer).value
            throw Failure.removalInProgress
        }
        do {
            try await store.add(host)
        } catch {
            await undoPairing(with: host, dialer, if: isNew).value
            throw error
        }
        guard !(isNew && Task.isCancelled) else {
            // Here first, because a new pairing can start as soon as the host has been asked.
            try? await removeFromList(host)
            undoPairing(with: host, dialer)
            throw CancellationError()
        }
        unsettledPairings -= 1
        // The user would otherwise remove the pairing that was just made.
        notices.dismissAll(about: .host(host.id))
        await readHosts()
        reconnect(to: host)
        return host
    }

    /// Whether no removal or other pairing is under way that could end a new pairing.
    private var canPair: Bool { removals.isEmpty && unsettledPairings == 0 }

    /// Asks a host to forget a pairing that this Mac doesn't keep, and settles it.
    ///
    /// Until that is done, nobody can pair. Otherwise it could end a newer pairing with the same host.
    ///
    /// - Parameters:
    ///   - isNeeded: Whether the host has to forget it at all.
    ///   - isSaved: Whether the host is known to have saved it.
    /// - Returns: The attempt. It has its own task, because the one that paired may be canceled.
    @discardableResult
    private func undoPairing(
        with host: PairedHost, _ dialer: any RemoteMacDialing, if isNeeded: Bool = true, isSaved: Bool = true
    ) -> Task<Void, Never> {
        if isNeeded { startedRemovals.append(host.id) }
        return Task {
            if isNeeded {
                do { try await dialer.unpair(from: host) } catch { reportThatItListsThisMac(host, isKnown: isSaved) }
            }
            unsettledPairings -= 1
        }
    }

    private func reportThatItListsThisMac(_ host: PairedHost, isKnown: Bool = true) {
        let row = RemoteMacsSettingsSnapshot.Host(id: host.id.hex, name: host.profile.name, pairedAt: host.pairedAt)
        notices.add(RemoteMacNotice(
            about: .host(host.id), text: isKnown ? row.stillListsThisMacMessage : row.mayListThisMacMessage
        ))
    }

    /// Forgets a host on this Mac. It is gone from ``entries`` even when that can't be saved.
    private func removeFromList(_ host: PairedHost) async throws {
        do {
            try await store.removeHost(host.id)
        } catch {
            hosts.removeAll { $0.id == host.id }
            await readHosts()
            notices.add(RemoteMacNotice(about: .host(host.id), text: String(
                localized: "remoteMac.error.hostRemovalNotSaved",
                defaultValue: "\(host.profile.name) was removed, but the change couldn't be saved. It may be listed again after dmux restarts."
            )))
            throw error
        }
        await readHosts()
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
    /// be asked, which takes some seconds to find out. ``notices`` then tells the user, whoever
    /// asked for the removal.
    ///
    /// - Throws: `PairedMacStoreError` when the removal couldn't be saved, because the file can't be
    ///   read or written. The host is gone from ``entries`` and can't be dialed anyway, but it may
    ///   come back after the app restarts.
    func remove(_ id: RemoteMacID) async throws -> Removal {
        // Two at a time could end a pairing that is made after the first one is done.
        guard !removals.contains(id) else { return .alreadyRunning }
        guard let host = hosts.first(where: { $0.id == id }) else { return .removedOnBoth }
        removals.insert(id)
        startedRemovals.append(id)
        defer { removals.remove(id) }
        // The link has to end first. On a live one, closing a pane closes its terminal on the host.
        links[id]?.provider.stop()
        RemoteMacPaneCloser(catalog: catalog, machine: .device(host.deviceInstance))
            .closeAll(in: AppDelegate.shared?.liveWorkspaceIdentityTabManagers().flatMap(\.tabs) ?? [])
        follower.stopFollowing(id)
        endLink(to: id)
        show()

        var removal = Removal.hostStillListsThisMac
        do {
            try await makeDialer(try await keys.identity()).unpair(from: host)
            removal = .removedOnBoth
        } catch {
            // The pairing goes either way.
            reportThatItListsThisMac(host)
        }
        try await removeFromList(host)
        return removal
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

    /// Opens one of a host's workspaces as a new workspace here, unless it is open already.
    ///
    /// - Parameter focus: Whether to select it, also when it was open. Its window comes to the front unless the user
    ///   went on to another one.
    /// - Throws: ``RemoteMacGroupError/closedHere`` when the user closed it, or its window, while it was opening.
    func open(workspaceID: String, on id: RemoteMacID, focus: Bool) async throws {
        let (host, provider) = try connectedHost(id)
        _ = try await inWindow { manager, new in
            try await follower.show(
                workspaceID: workspaceID, on: host, provider: provider, in: manager, new: new, select: focus
            )
        }
    }

    /// Opens one of a host's groups as a group here, in the window where a single workspace would open.
    ///
    /// A group that is open already is selected, and gets back what was closed or moved out of it here.
    ///
    /// - Parameter progress: Hears how many of the workspaces that have to open are done.
    func openGroup(
        _ groupID: String, on id: RemoteMacID, progress: @escaping @MainActor (_ done: Int, _ total: Int) -> Void
    ) async throws -> RemoteMacGroupOpening {
        let (host, provider) = try connectedHost(id)
        return try await inWindow { manager, new in
            try await follower.open(
                groupID: groupID, on: host, provider: provider, in: manager, new: new, progress: progress
            )
        }
    }

    /// Does something in the window where a new workspace opens. Without any, it makes one, as New Workspace does.
    ///
    /// - Parameter work: Takes the window, and once more if it is a new one.
    private func inWindow<Result>(
        _ work: (_ manager: TabManager, _ new: RemoteMacNewWindow?) async throws -> Result
    ) async throws -> Result {
        // The last session's windows may still be on their way.
        if windows.preferred == nil { await whenWindowsAreRestored() }
        if let manager = windows.preferred { return try await work(manager, nil) }
        guard let new = RemoteMacNewWindow(in: windows) else { throw Failure.noWindow }
        defer { new.finish() }
        return try await work(new.manager, new)
    }

    func inTurn<Value: Sendable>(
        ofHosts hostIDs: Set<String>, _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        // Always in the same order, so that two that need the same turns can't wait for each other.
        guard let next = hostIDs.min() else { return try await work() }
        let others = hostIDs.subtracting([next])
        guard let id = RemoteMacID(hex: next) else { return try await inTurn(ofHosts: others, work) }
        return try await follower.turns.add(for: id) { [self] in
            defer {
                // Panes that come back start a pass, but a group can have come back without any.
                if let host = hosts.first(where: { $0.id == id }), let provider = links[id]?.provider {
                    follower.panesWereRestored(on: host, provider: provider)
                }
            }
            return try await inTurn(ofHosts: others, work)
        }.value
    }

    // MARK: New workspaces in a followed group

    var groupWorkspaces: RemoteMacGroupWorkspaceStarter { RemoteMacGroupWorkspaceStarter(hosts: self, clock: clock) }

    /// The link to a group's host, also while it isn't connected. It has the host's last list.
    func provider(for follows: FollowedGroup) -> DeviceSurfaceProvider? {
        RemoteMacID(hex: follows.hostID).flatMap { links[$0]?.provider }
    }

    /// The host with this ID, if it can be asked for something now.
    ///
    /// - Throws: ``RemoteMacGroupWorkspaceError``.
    func connection(to hostID: String) async throws -> (host: PairedHost, provider: DeviceSurfaceProvider) {
        if !hasReadHosts { await readHosts() }
        guard let id = RemoteMacID(hex: hostID), let host = hosts.first(where: { $0.id == id }) else {
            throw RemoteMacGroupWorkspaceError.notPaired
        }
        guard let provider = links[id]?.provider, provider.link.isConnected else {
            throw RemoteMacGroupWorkspaceError.away(host: host.profile.name)
        }
        return (host, provider)
    }

    private func connectedHost(_ id: RemoteMacID) throws -> (host: PairedHost, provider: DeviceSurfaceProvider) {
        guard let host = hosts.first(where: { $0.id == id }), let provider = links[id]?.provider,
              provider.link.isConnected else { throw DeviceLinkError.notConnected }
        return (host, provider)
    }

    /// Makes the link once the keychain gives out the key.
    private func openLink(to id: RemoteMacID) async {
        do {
            let identity = try await keys.identity()
            guard !Task.isCancelled else { return }
            openings[id] = nil
            guard let host = hosts.first(where: { $0.id == id }) else { return }
            keyFailures[id] = nil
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
        // The Mac in use sets the size of a terminal, unless the host's user chose something else. Otherwise the
        // smallest window would.
        provider.preferredSizingPolicy = TerminalSizingPolicy(mode: .latest)
        provider.onPublish = { [weak self] in self?.linkDidPublish(host.id) }
        links[host.id] = Link(provider: provider, runtime: runtime)
        catalog.register(provider)
        // The first look at the record is what starts connecting.
        provider.update(record: record)
    }

    /// Something about a host changed: its list, or how the link is doing.
    private func linkDidPublish(_ id: RemoteMacID) {
        show()
        guard let host = hosts.first(where: { $0.id == id }), let provider = links[id]?.provider else { return }
        if provider.link.isConnected {
            follower.listChanged(on: host, provider: provider)
        } else {
            follower.connectionEnded(id)
        }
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
        follower.connectionEnded(id)
        catalog.unregister(machine: link.provider.machine)
    }

    /// Ends every connection that a policy now forbids.
    ///
    /// Each one dials again at once. The dialer asks the policy first, so nothing is sent and the
    /// link stops there with the reason.
    private func policyMayHaveChanged() {
        guard !isAllowed() else { return }
        for search in searches.values { search.cancel() }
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
        // A window or a saved group can come back while its host is connected and has nothing new to send.
        for host in hosts {
            if let provider = links[host.id]?.provider { follower.panesWereRestored(on: host, provider: provider) }
        }
    }

    func retry(_ machine: SurfaceMachineID, in status: DeviceTerminalAttachmentStatus) -> Bool {
        guard let id = machine.pairedHostID else { return false }
        Task {
            if !hosts.contains(where: { $0.id == id }) { await readHosts() }
            if entry(for: machine) != nil {
                connect(id)
            } else {
                // The catalog may not know this pane any more, so it is told directly.
                status.show(noticeWithoutLink(to: machine))
            }
        }
        return true
    }

    /// Tells the panes of paired Macs how it goes, also those of Macs without a link.
    private func showInPanes() {
        for link in links.values { link.provider.showLinkInPanes() }
        guard hasReadHosts else { return }
        let linked = Set(links.values.map(\.provider.machine))
        catalog.showInWaitingPanes { pane in
            let machine = pane.resource.machine
            guard machine.pairedHostID != nil, !linked.contains(machine) else { return nil }
            return noticeWithoutLink(to: machine)
        }
    }

    private func entry(for machine: SurfaceMachineID) -> Entry? {
        entries.first { machine == .device($0.host.deviceInstance) }
    }

    private func noticeWithoutLink(to machine: SurfaceMachineID) -> DeviceWaitingPaneNotice {
        if let entry = entry(for: machine) {
            // It may be waiting for this Mac's key, or have failed to get it.
            return DeviceWaitingPaneNotice(phase: entry.phase, list: .pending, isListed: false)
        }
        return .blocked(
            pairingsAreUnreadable
                ? DeviceLinkFailure.classify(PairedMacStoreError.unreadable, hostName: "").message
                : String(
                    localized: "remoteMac.error.paneNotPaired",
                    defaultValue: "This Mac is no longer paired with the Mac of this terminal. Pair again with File > Connect to Remote dmux Host."
                )
        )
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
        showInPanes()
    }

    private func entry(for host: PairedHost) -> Entry {
        guard let provider = links[host.id]?.provider else {
            let failure = keyFailures[host.id]
            let phase: DeviceLink.Phase = openings[host.id] == nil
                ? failure.map { .blocked($0) } ?? .idle : .connecting(attempt: 1)
            return Entry(
                host: host, phase: phase, failure: failure?.message, workspaces: [],
                isRemoving: removals.contains(host.id)
            )
        }
        return Entry(
            host: host,
            phase: provider.link.phase,
            failure: provider.link.phase == .idle ? nil : provider.link.lastFailure?.message,
            workspaces: provider.info.remoteWorkspaces ?? [],
            terminalCounts: provider.terminalWorkspaceIDs.values.reduce(into: [:]) { $0[$1, default: 0] += 1 },
            groups: RemoteMacWorkspaceGroup.byWorkspace(
                provider.link.mirror.workspaces.orderedRecords, groups: provider.link.mirror.groups.orderedRecords
            ),
            isRemoving: removals.contains(host.id),
            needsPairing: provider.link.phase != .connected && provider.link.lastFailure?.needsPairing == true
        )
    }
}
