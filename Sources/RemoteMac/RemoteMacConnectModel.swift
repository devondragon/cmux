import CmuxRemoteMac
import Foundation
import Observation

/// Fork: the list, selection and actions of the window that connects to paired hosts.
@MainActor
@Observable
final class RemoteMacConnectModel {
    private(set) var hasLoaded = false
    /// The host that the buttons are for.
    private(set) var selection: RemoteMacID?
    /// Why the last workspace or group, or a part of it, didn't open.
    private var openingProblem: RemoteMacNotice?
    /// The workspace that is being opened.
    private(set) var openingWorkspace: String?
    /// The group that is being opened.
    private(set) var openingGroup: RemoteMacGroupProgress?
    /// The pairing form, while it is open.
    var pairing: RemoteMacPairingDraft? {
        didSet { if pairing == nil { search?.cancel() } }
    }
    /// The address form, while it is open.
    var addressEdit: RemoteMacAddressDraft?
    /// The host that the user is asked about before it is removed.
    var removalCandidate: RemoteMacConnectRow?

    /// Runs once a workspace, or a group with all of its workspaces, has opened, unless a form is open.
    @ObservationIgnored var onOpened: () -> Void = {}

    /// Runs when an opening is over, however it went, after everything else.
    @ObservationIgnored var onOpeningEnded: () -> Void = {}

    @ObservationIgnored private let hosts: any RemoteMacHostList
    @ObservationIgnored private var pairingRun: Task<Void, Never>?
    /// Looks for Macs while the pairing form is open.
    @ObservationIgnored private var search: Task<Void, Never>?

    init(hosts: any RemoteMacHostList) {
        self.hosts = hosts
    }

    /// Whether a workspace or a group is being opened. No other one can be opened then.
    var isOpening: Bool { openingWorkspace != nil || openingGroup != nil }

    /// Whether the user hasn't dismissed yet why the last opening failed.
    var hasOpeningProblem: Bool { openingProblem != nil }

    /// The paired hosts in the order in which they were paired.
    var rows: [RemoteMacConnectRow] {
        hosts.entries.map(RemoteMacConnectRow.init(entry:))
    }

    /// What the user hasn't dismissed yet. Results of removals outlive this window.
    var notices: [RemoteMacNotice] {
        hosts.notices.unread + (openingProblem.map { [$0] } ?? [])
    }

    var selectedRow: RemoteMacConnectRow? { rows.first { $0.id == selection } }

    /// Why the list can't be trusted, or nil.
    var pairingsProblem: String? {
        guard hosts.pairingsAreUnreadable else { return nil }
        return String(
            localized: "remoteMac.connect.unreadable",
            defaultValue: "The list of paired Macs can't be read, so dmux can't connect to another Mac."
        )
    }

    /// Reads the paired hosts again. Selects a connected one, or else the first, unless something
    /// already is selected.
    func reload() async {
        await hosts.readHosts()
        hasLoaded = true
        guard selectedRow == nil else { return }
        let rows = rows
        selection = (rows.first { $0.state == .connected } ?? rows.first)?.id
    }

    /// Ends what belongs to a window that closes. The next window may take over this model.
    func windowWillClose() {
        endPairing()
        addressEdit = nil
        removalCandidate = nil
        // The next window has to become key before it shows the list.
        hasLoaded = false
    }

    // MARK: Connecting

    /// Selects a host without connecting to it.
    func select(_ id: RemoteMacID?) {
        selection = id
    }

    /// Connects to the selected host unless it is connected or on the way.
    func connectSelection() {
        guard let row = selectedRow, row.actions.contains(.connect) else { return }
        hosts.connect(row.id)
    }

    func disconnectSelection() {
        guard let row = selectedRow, row.actions.contains(.disconnect) else { return }
        hosts.disconnect(row.id)
    }

    /// Opens one of a host's workspaces as a workspace here.
    func open(workspaceID: String, on host: RemoteMacID) async {
        guard let row = rows.first(where: { $0.id == host }), !isOpening else { return }
        let onOpened = onOpened
        openingProblem = nil
        openingWorkspace = workspaceID
        var problem: String?
        do {
            try await hosts.open(workspaceID: workspaceID, on: row.id, focus: true)
        } catch RemoteMacGroupError.closedHere {
            // The user knows why it isn't there.
        } catch {
            problem = message(for: error, hostName: row.name)
        }
        endOpening(on: host, problem: problem, onOpened)
    }

    /// Opens one of a host's groups as a group here.
    ///
    /// It goes on when the window closes. Workspaces that didn't open are named in ``notices``.
    func openGroup(_ groupID: String, on host: RemoteMacID) async {
        guard let row = rows.first(where: { $0.id == host }), !isOpening,
              let group = row.sections.compactMap(\.group).first(where: { $0.id == groupID }) else { return }
        let onOpened = onOpened
        openingProblem = nil
        openingGroup = RemoteMacGroupProgress(id: groupID, host: host)
        let problem: String?
        do {
            let opening = try await hosts.openGroup(groupID, on: host) { [weak self] done, total in
                self?.openingGroup = RemoteMacGroupProgress(id: groupID, host: host, done: done, total: total)
            }
            problem = opening.failed.isEmpty
                ? nil
                : RemoteMacGroupProblem(
                    failed: opening.failed, of: group.name, windowLimit: opening.windowLimit
                ).text
        } catch {
            problem = RemoteMacGroupProblem(error, group: group.name)?.text ?? message(for: error, hostName: row.name)
        }
        endOpening(on: host, problem: problem, onOpened)
    }

    /// - Parameter onOpened: From when the opening began. The user may have closed that window and opened
    ///   another one, which stays.
    private func endOpening(on host: RemoteMacID, problem: String?, _ onOpened: () -> Void) {
        // Before the window closes, because the next one takes over only what is still being opened.
        openingWorkspace = nil
        openingGroup = nil
        openingProblem = problem.map { RemoteMacNotice(about: .host(host), text: $0) }
        // What the user has typed in a form would go away with the window.
        if problem == nil, pairing == nil, addressEdit == nil, removalCandidate == nil { onOpened() }
        onOpeningEnded()
    }

    func dismissNotice(_ id: UUID) {
        if openingProblem?.id == id { openingProblem = nil }
        hosts.notices.dismiss(id)
    }

    // MARK: Pairing

    func startPairing() {
        guard pairing == nil else { return }
        let draft = RemoteMacPairingDraft()
        pairing = draft
        search = Task { [weak self, hosts] in
            for await findings in hosts.findHosts() {
                guard !Task.isCancelled, let self, pairing?.id == draft.id else { return }
                pairing?.show(withoutPairedHosts(findings))
            }
            guard let self, pairing?.id == draft.id else { return }
            pairing?.isSearching = false
        }
    }

    /// A paired host is in the list of hosts already, unless it has forgotten this Mac.
    private func withoutPairedHosts(_ findings: RemoteMacFindings) -> RemoteMacFindings {
        let paired = Set(hosts.entries.filter { !$0.needsPairing }.map(\.id))
        return RemoteMacFindings(
            hosts: findings.hosts.filter { !paired.contains($0.id) }, isLocalNetworkDenied: findings.isLocalNetworkDenied
        )
    }

    /// Checks what was typed, and then pairs.
    ///
    /// - Returns: The attempt, or nil when nothing was dialed.
    @discardableResult
    func pair() -> Task<Void, Never>? {
        guard let draft = pairing, draft.canPair else { return nil }
        let host = draft.selectedHost
        let (address, code) = (host?.address.display ?? draft.address, draft.code)
        let name = host?.name ?? address.trimmingCharacters(in: .whitespacesAndNewlines)
        // A typo is easier to fix while both fields are still filled in.
        guard RemoteMacAddress(typed: address) != nil else {
            pairing?.problem = message(for: RemoteMacHosts.Failure.invalidAddress, hostName: address)
            return nil
        }
        guard PairingCode(typed: code) != nil else {
            pairing?.problem = message(for: RemoteMacConnectionError.codeNotAccepted, hostName: address)
            return nil
        }
        pairing?.problem = nil
        pairing?.isPairing = true
        // What is found from here on must not change what the form shows.
        pairing?.choice = host.map { .found($0.id) } ?? .address
        let run = Task {
            do {
                let host = try await hosts.pair(address: address, code: code)
                guard pairing?.id == draft.id else { return }
                pairing = nil
                selection = host.id
            } catch {
                guard pairing?.id == draft.id else { return }
                pairing?.code = ""
                pairing?.isPairing = false
                pairing?.problem = message(for: error, hostName: name)
            }
        }
        pairingRun = run
        return run
    }

    /// Forgets the form and its code, and ends the attempt. Call it when the form is gone, however it closed.
    ///
    /// If the other Mac has accepted the code already, it is asked to forget this one again.
    func endPairing() {
        pairing = nil
        pairingRun?.cancel()
        pairingRun = nil
    }

    // MARK: Changing a pairing

    func startEditingAddress() {
        guard let row = selectedRow, row.actions.contains(.editAddress) else { return }
        addressEdit = RemoteMacAddressDraft(
            id: row.id, name: row.name, currentAddress: row.address, address: row.address
        )
    }

    func saveAddress() async {
        guard let draft = addressEdit, !draft.isSaving else { return }
        addressEdit?.problem = nil
        addressEdit?.isSaving = true
        do {
            try await hosts.setAddress(draft.address, for: draft.id)
            if addressEdit?.id == draft.id { addressEdit = nil }
        } catch {
            guard addressEdit?.id == draft.id else { return }
            addressEdit?.isSaving = false
            addressEdit?.problem = message(for: error, hostName: draft.name)
        }
    }

    func askToRemoveSelection() {
        guard let row = selectedRow, row.actions.contains(.remove) else { return }
        removalCandidate = row
    }

    /// Removes a host after the user confirmed it. This takes some seconds when the host is away.
    func remove(_ id: RemoteMacID) async {
        // The notices say what went wrong.
        _ = try? await hosts.remove(id)
        if selection == id { selection = nil }
    }

    private func message(for error: any Error, hostName: String) -> String {
        if let failure = error as? RemoteMacHosts.Failure, let message = failure.errorDescription { return message }
        return DeviceLinkFailure.classify(error, hostName: hostName, isPairedMac: true).message
    }
}
