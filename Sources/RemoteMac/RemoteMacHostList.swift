import CmuxRemoteMac
import CmuxSettingsUI
import Foundation

/// Fork: what the Connect window needs from the paired hosts.
@MainActor
protocol RemoteMacHostList: AnyObject {
    var entries: [RemoteMacHosts.Entry] { get }
    var pairingsAreUnreadable: Bool { get }

    func readHosts() async
    func connect(_ id: RemoteMacID)
    func disconnect(_ id: RemoteMacID)
    func open(workspaceID: String, on id: RemoteMacID, focus: Bool) async throws
    func pair(address: String, code: String) async throws -> PairedHost
    func setAddress(_ typed: String, for id: RemoteMacID) async throws
    func remove(_ id: RemoteMacID) async throws -> RemoteMacHosts.Removal
}

extension RemoteMacHostList {
    /// Removes a pairing. The settings page and the Connect window both use this.
    ///
    /// - Returns: What the user has to know about it, or nil.
    func removeAndExplain(_ id: RemoteMacID) async -> String? {
        guard let host = entries.first(where: { $0.id == id })?.host else { return nil }
        do {
            switch try await remove(id) {
            case .removedOnBoth:
                return nil
            case .hostStillListsThisMac:
                return RemoteMacsSettingsSnapshot.Host(
                    id: id.hex, name: host.profile.name, pairedAt: host.pairedAt
                ).stillListsThisMacMessage
            }
        } catch {
            return String(
                localized: "remoteMac.error.hostRemovalNotSaved",
                defaultValue: "\(host.profile.name) was removed, but the change couldn't be saved. It may be listed again after dmux restarts."
            )
        }
    }
}
