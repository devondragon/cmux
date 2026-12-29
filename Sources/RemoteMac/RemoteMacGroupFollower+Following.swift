import CmuxRemoteMac
import CmuxWorkspaces
import Foundation

/// Fork: keeps the groups in step with their hosts.
///
/// A pass over a host's groups runs after each change of its list, after each connection, after something
/// opened here, and after a restore. What the user does here starts none: a plan finds out later what was closed.
extension RemoteMacGroupFollower {
    // MARK: What happened

    /// The host published something. Returns at once, and does nothing without a followed group.
    func listChanged(on host: PairedHost, provider: DeviceSurfaceProvider) {
        guard isCurrent(provider.link) else { return }
        let places = places(following: host.id)
        guard !places.isEmpty else { return }
        // Noted now, because the next list can come before the pass and not have the group any more.
        for follows in places.compactMap(\.group.follows) where memories[host.id]?.seenGroups.contains(follows.groupID) != true {
            noteSeen(follows, in: list(of: follows.groupID, provider), from: host.id)
        }
        followLater(host.id, provider: provider)
    }

    /// The host is away. Its next list is a first one again.
    func connectionEnded(_ id: RemoteMacID) {
        memories[id] = nil
    }

    /// Workspaces of a host came back in a window, a group or alone. The restore may still be going on, but it
    /// is over when the pass begins.
    func panesWereRestored(on host: PairedHost, provider: DeviceSurfaceProvider) {
        memories[host.id]?.settledLists = [:]
        followLater(host.id, provider: provider)
    }

    /// Makes this host's groups ordinary ones, because its pairing is removed here.
    func stopFollowing(_ id: RemoteMacID) {
    }

    // MARK: Memory

    /// Remembers that the host still knows the group, if this list says so.
    func noteSeen(_ record: FollowedGroup, in list: HostGroupList, from host: RemoteMacID) {
        guard list.knows(record) else { return }
        memories[host, default: RemoteMacConnectionMemory()].seenGroups.insert(record.groupID)
    }

    /// Remembers that nothing is left to do for the group until the host sends another list.
    func noteSettled(_ work: Work) {
        guard work.group != nil, isCurrent(work.provider.link) else { return }
        memories[work.host, default: RemoteMacConnectionMemory()].settledLists[work.record.groupID] = work.list
    }

    // MARK: Passes

    /// Looks through the host's groups once everything before is done. A change that comes before then is
    /// part of it, and one that comes later causes another pass.
    func followLater(_ host: RemoteMacID, provider: DeviceSurfaceProvider) {
    }

    /// The local groups that follow a group of this host. This looks at no workspaces.
    private func places(following host: RemoteMacID) -> [Place] {
        managers().flatMap { manager in
            manager.workspaceGroups.filter { $0.follows?.hostID == host.hex }.map { (manager, $0) }
        }
    }
}
