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
        for place in places(following: id) { place.manager.setFollowedGroup(groupId: place.group.id, nil) }
        memories[id] = nil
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
        // A new link to the host has another provider, and the old one has nothing more to say.
        guard waitingPasses.updateValue(provider, forKey: host) == nil else { return }
        turns.add(for: host) { [self] in
            guard let provider = waitingPasses.removeValue(forKey: host) else { return }
            await follow(host, provider)
        }
    }

    private func follow(_ host: RemoteMacID, _ provider: DeviceSurfaceProvider) async {
        var hasReleased: Bool
        repeat {
            hasReleased = false
            for groupID in places(following: host).compactMap(\.group.follows?.groupID) {
                guard isCurrent(provider.link) else { return }
                guard memories[host]?.settledLists[groupID] != list(of: groupID, provider),
                      memories[host]?.unconfirmedPositions[groupID] != provider.link.listPosition,
                      await follow(groupID, on: host, provider) else { continue }
                // Another group may have waited for the workspace that this one let go.
                let settled = memories[host]?.settledLists[groupID]
                memories[host]?.settledLists = settled.map { [groupID: $0] } ?? [:]
                hasReleased = true
            }
        } while hasReleased
    }

    /// Brings one group in line with the host.
    ///
    /// Something leaves or closes only because of a list that the host sent as a whole on this connection.
    /// Without one, everything stays, and the next change or connection tries again.
    ///
    /// - Returns: Whether a workspace left the group and is still open.
    private func follow(_ groupID: String, on host: RemoteMacID, _ provider: DeviceSurfaceProvider) async -> Bool {
        guard let place = place(ofGroup: groupID, on: host),
              var work = await work(on: groupID, of: host, provider: provider, in: place.manager),
              // A pass makes no group, also if the user ungrouped this one during the wait.
              work.group != nil else { return false }
        var removal: FollowedGroupPlan
        repeat {
            guard let plan = plan(for: &work) else { return false }
            // Before anything else, because half a change can look like a removal.
            if plan.removesAnything, !work.isWhole, !(await fetchWholeList(&work)) { return false }
            // New workspaces come first. A group whose workspaces are all replaced would end otherwise.
            await fill(&work) { _, _ in }
            guard isCurrent(provider.link), let next = self.plan(for: &work) else { return false }
            removal = next
        } while removal.removesAnything && !work.isWhole
        // Nothing waits from here on.
        let hasReleased = remove(removal, &work)
        _ = settle(&work)
        noteSettled(work)
        return hasReleased
    }

    /// Asks the host for its list, and takes it over if nothing newer came in the meantime. If something did,
    /// or comes later, another pass asks again.
    private func fetchWholeList(_ work: inout Work) async -> Bool {
        let link = work.provider.link, groupID = work.record.groupID
        // Noted before the wait. A change that overtakes the answer moves the list on, and has to be asked for.
        // A refusal doesn't move it, and an answer that never fits moves it only once.
        memories[work.host, default: RemoteMacConnectionMemory()].unconfirmedPositions[groupID] = link.listPosition
        work.fetched = await link.fetchNow()
        guard isCurrent(link) else { return false }
        refresh(&work)
        guard work.fetched != nil, work.isWhole else { return false }
        memories[work.host]?.unconfirmedPositions[groupID] = nil
        return true
    }

    // MARK: Leaving and closing

    /// Takes out what the host took out of the group, and closes what it closed.
    ///
    /// Each one is struck from the record only when it is done. Struck earlier, it would be taken for one that
    /// the user put into the group, and stay for good.
    ///
    /// - Returns: Whether a workspace left the group.
    private func remove(_ plan: FollowedGroupPlan, _ work: inout Work) -> Bool {
        guard let group = work.group else { return false }
        let manager = work.manager
        for id in plan.leaves {
            // The next member becomes the header if this one is it. The last member ends the group.
            for member in members(showing: id, of: group, in: manager, work.provider) {
                manager.removeWorkspaceFromGroup(workspaceId: member.id)
            }
            forget(id, in: group)
        }
        let closer = RemoteMacPaneCloser(catalog: catalog, machine: work.provider.machine)
        for id in plan.closes {
            for member in members(showing: id, of: group, in: manager, work.provider) { closer.close(id, in: member) }
            forget(id, in: group)
        }
        return !plan.leaves.isEmpty
    }

    /// Strikes a workspace from the record, as if it had never been open here.
    private func forget(_ id: String, in group: UUID) {
        guard let place = place(of: group), var record = place.group.follows else { return }
        record.opened.remove(id)
        record.dismissed.remove(id)
        // Another member has its place. If it comes back as the host's header, it becomes the header again.
        if record.header == id { record.header = nil }
        place.manager.setFollowedGroup(groupId: group, record)
    }

    /// The members that are the view of this workspace of the host. It can be open more than once. A workspace of the
    /// user that has a tab of it is none of them.
    private func members(
        showing id: String, of group: UUID, in manager: TabManager, _ provider: DeviceSurfaceProvider
    ) -> [Workspace] {
        manager.hostViews(of: provider.machine, in: catalog)
            .filter { $0.workspace.groupId == group && $0.contents.view == id }.map(\.workspace)
    }

    /// The local groups that follow a group of this host. This looks at no workspaces.
    private func places(following host: RemoteMacID) -> [Place] {
        managers().flatMap { manager in
            manager.workspaceGroups.filter { $0.follows?.hostID == host.hex }.map { (manager, $0) }
        }
    }
}
