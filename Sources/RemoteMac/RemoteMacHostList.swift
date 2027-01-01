import CmuxRemoteMac
import Foundation

/// Fork: what the Connect window needs from the paired hosts.
@MainActor
protocol RemoteMacHostList: AnyObject {
    var entries: [RemoteMacHosts.Entry] { get }
    var pairingsAreUnreadable: Bool { get }
    var notices: RemoteMacNotices { get }

    func readHosts() async
    func connect(_ id: RemoteMacID)
    func disconnect(_ id: RemoteMacID)
    func open(workspaceID: String, on id: RemoteMacID, focus: Bool) async throws
    func openGroup(
        _ groupID: String, on id: RemoteMacID, progress: @escaping @MainActor (_ done: Int, _ total: Int) -> Void
    ) async throws -> RemoteMacGroupOpening
    /// Searches for Macs to pair with until the stream has no consumer any more.
    func findHosts() -> AsyncStream<RemoteMacFindings>
    func pair(address: String, code: String) async throws -> PairedHost
    func setAddress(_ typed: String, for id: RemoteMacID) async throws
    func remove(_ id: RemoteMacID) async throws -> RemoteMacHosts.Removal
}
