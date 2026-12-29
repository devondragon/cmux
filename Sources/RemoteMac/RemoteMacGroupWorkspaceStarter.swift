import CmuxSurfaceCatalogModel
import CmuxWorkspaces
import Foundation
import OSLog

/// Fork: makes the new workspaces of a followed group on its host.
///
/// Each command sends one request, and never a second one: without an answer, the host may have made the
/// workspace all the same. The follower then opens it later, in the background.
@MainActor
final class RemoteMacGroupWorkspaceStarter {
    private static let log = Logger(subsystem: "dev.cmux", category: "remote-mac-groups")
    /// How long a script waits for everything: the request, earlier work for the host, and the opening.
    private static let limit = Duration.seconds(30)

    private let hosts: RemoteMacHosts
    private let clock: any Clock<Duration>

    init(hosts: RemoteMacHosts, clock: any Clock<Duration>) {
        self.hosts = hosts
        self.clock = clock
    }

    /// Whether the host still has the group. It counts as gone only if the host's last list doesn't have it.
    func isStillThere(_ follows: FollowedGroup) -> Bool {
        guard let provider = hosts.provider(for: follows), provider.link.mirror.groups.hasState else { return true }
        return hosts.follower.list(of: follows.groupID, provider).group != nil
    }

    /// Makes a workspace for the user, and selects it unless they have selected something else meanwhile.
    ///
    /// Returns at once. What goes wrong appears in the workspace that is selected now.
    func start(inFollowedGroup groupID: UUID, of manager: TabManager) {
        let origin = manager.selectedWorkspace, selection = manager.selectedTabId
        let hostID = manager.workspaceGroups.first { $0.id == groupID }?.follows?.hostID ?? ""
        Task {
            do {
                select(try await make(in: groupID, of: manager, title: nil), in: manager, insteadOf: selection)
            } catch let error as RemoteMacGroupWorkspaceError {
                // The user closed it, and knows why it isn't there.
                if case .notOpened(_, isClosedHere: true) = error { return }
                let workspace = manager.tabs.first { $0 === origin } ?? manager.selectedWorkspace
                workspace?.showNewWorkspaceFailure(error, hostID: hostID)
            } catch {
                // The group was closed before the host was asked.
            }
        }
    }

    /// Makes a workspace for a script.
    ///
    /// - Parameter select: Whether to select it, unless the user has selected something else meanwhile.
    /// - Returns: The workspace here.
    /// - Throws: `RemoteMacGroupWorkspaceError`, or `RemoteMacGroupError.closedHere` when the group was closed
    ///   before the host was asked.
    func create(
        inFollowedGroup groupID: UUID, of manager: TabManager, title: String?, select: Bool
    ) async throws -> UUID {
        let selection = manager.selectedTabId
        let work = Task { try await make(in: groupID, of: manager, title: title) }
        // Only the first result counts. After the time limit, the work may go on, but nobody hears of it.
        let (results, result) = AsyncStream<Result<UUID, any Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        Task { result.yield(await work.result) }
        let deadline = Task { [clock] in
            try await clock.sleep(for: Self.limit)
            result.yield(.failure(RemoteMacGroupWorkspaceError.timedOut))
        }
        defer {
            deadline.cancel()
            // Nothing is sent any more that wasn't sent yet.
            work.cancel()
        }
        var iterator = results.makeAsyncIterator()
        guard let first = await iterator.next() else { throw CancellationError() }
        let id = try first.get()
        if select { self.select(id, in: manager, insteadOf: selection) }
        return id
    }

    /// Asks the host once, and opens what it made in the background.
    private func make(in groupID: UUID, of manager: TabManager, title: String?) async throws -> UUID {
        guard let follows = manager.workspaceGroups.first(where: { $0.id == groupID })?.follows else {
            throw RemoteMacGroupError.closedHere
        }
        let (host, provider) = try await hosts.connection(for: follows)
        try Task.checkCancellation()
        let name = host.profile.name
        let made: String
        do {
            made = try await provider.createRemoteWorkspace(name: title, groupID: follows.groupID).id
        } catch {
            Self.log.error("a host made no workspace for a group: \(String(describing: type(of: error)), privacy: .public)")
            throw RemoteMacGroupWorkspaceError(error, host: name)
        }
        do {
            return try await hosts.follower.show(
                workspaceID: made, on: host, provider: provider, in: manager, onlyIn: groupID, select: false
            )
        } catch {
            throw RemoteMacGroupWorkspaceError.notOpened(
                host: name, isClosedHere: error as? RemoteMacGroupError == .closedHere
            )
        }
    }

    /// Selects it as a new local workspace is selected, so no window comes to the front.
    private func select(_ id: UUID, in manager: TabManager, insteadOf selection: UUID?) {
        guard manager.selectedTabId == selection, let workspace = manager.tabs.first(where: { $0.id == id }) else { return }
        manager.selectWorkspace(workspace)
    }
}
