import CmuxRemoteMac
import Foundation
import Observation

/// Fork: the list, selection and actions of the window that connects to paired hosts.
@MainActor
@Observable
final class RemoteMacConnectModel {
    private(set) var hasLoaded = false
    /// The host whose workspaces are listed. ``choose(_:)`` also connects to it.
    private(set) var selection: RemoteMacID?
    /// What the user should know about the last removal or attempt to open a workspace.
    private(set) var notice: String?
    /// The workspace that is being opened.
    private(set) var openingWorkspace: String?
    /// The pairing form, while it is open.
    var pairing: RemoteMacPairingDraft?
    /// The address form, while it is open.
    var addressEdit: RemoteMacAddressDraft?
    /// The host that the user is asked about before it is removed.
    var removalCandidate: RemoteMacConnectRow?

    /// Runs once a workspace has opened.
    @ObservationIgnored var onOpened: () -> Void = {}

    private var removing: Set<RemoteMacID> = []
    @ObservationIgnored private let hosts: any RemoteMacHostList
    @ObservationIgnored private var pairingRun: Task<Void, Never>?

    init(hosts: any RemoteMacHostList) {
        self.hosts = hosts
    }

    /// The paired hosts in the order in which they were paired.
    var rows: [RemoteMacConnectRow] {
        hosts.entries.map { RemoteMacConnectRow(entry: $0, isRemoving: removing.contains($0.id)) }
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

    /// Reads the paired hosts again. A connected one is selected, unless something already is.
    /// This connects to nothing.
    func reload() async {
        await hosts.readHosts()
        hasLoaded = true
        if selectedRow == nil { selection = rows.first { $0.state == .connected }?.id }
    }

    // MARK: Connecting

    /// Selects a host, and connects to it unless it is connected or on the way.
    func choose(_ id: RemoteMacID?) {
        selection = id
        connectSelection()
    }

    func connectSelection() {
        guard let row = selectedRow, row.actions.contains(.connect) else { return }
        hosts.connect(row.id)
    }

    func disconnectSelection() {
        guard let row = selectedRow, row.actions.contains(.disconnect) else { return }
        hosts.disconnect(row.id)
    }

    /// Opens one of the selected host's workspaces as a workspace here.
    func open(workspaceID: String) async {
        guard let row = selectedRow, openingWorkspace == nil else { return }
        notice = nil
        openingWorkspace = workspaceID
        defer { openingWorkspace = nil }
        do {
            try await hosts.open(workspaceID: workspaceID, on: row.id, focus: true)
            onOpened()
        } catch {
            notice = message(for: error, hostName: row.name)
        }
    }

    func dismissNotice() {
        notice = nil
    }

    // MARK: Pairing

    func startPairing() {
        guard pairing == nil else { return }
        pairing = RemoteMacPairingDraft()
    }

    /// Checks what was typed, and then pairs.
    ///
    /// - Returns: The attempt, or nil when nothing was dialed.
    @discardableResult
    func pair() -> Task<Void, Never>? {
        guard let draft = pairing, draft.canPair else { return nil }
        let (address, code) = (draft.address, draft.code)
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
                pairing?.problem = message(
                    for: error, hostName: address.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
        }
        pairingRun = run
        return run
    }

    /// Forgets the form and its code, and ends the attempt. Call it when the form is gone, however it closed.
    ///
    /// The other Mac may have accepted the code already. The new host is then listed anyway.
    func endPairing() {
        pairing = nil
        pairingRun?.cancel()
        pairingRun = nil
    }

    // MARK: Changing a pairing

    func startEditingAddress() {
        guard let row = selectedRow, row.actions.contains(.editAddress) else { return }
        addressEdit = RemoteMacAddressDraft(id: row.id, name: row.name, address: row.address)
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
        guard removing.insert(id).inserted else { return }
        notice = nil
        let message = await hosts.removeAndExplain(id)
        removing.remove(id)
        if selection == id { selection = nil }
        if let message { notice = message }
    }

    private func message(for error: any Error, hostName: String) -> String {
        if let failure = error as? RemoteMacHosts.Failure, let message = failure.errorDescription { return message }
        return DeviceLinkFailure.classify(error, hostName: hostName, isPairedMac: true).message
    }
}
