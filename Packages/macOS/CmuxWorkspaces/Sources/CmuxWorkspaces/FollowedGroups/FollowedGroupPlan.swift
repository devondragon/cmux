/// What has to change in a followed group so that it matches the host again.
///
/// The plan is worked out from three things: what the group last got from the
/// host, what the host lists now, and what is open here. Making a plan changes
/// nothing. All IDs are the ones that the host uses.
///
/// ```swift
/// let plan = FollowedGroupPlan(record: record, list: list, view: view, hasSeenGroup: true)
/// if plan.removesAnything {
///     // Fetch the list again and make a new plan before removing anything.
/// }
/// ```
public struct FollowedGroupPlan: Equatable, Sendable {
    /// The record to store, but only after the plan was carried out.
    ///
    /// Workspaces in ``leaves`` and ``closes`` are already out of its `opened`.
    /// If it were stored before they left or closed, the next plan would take
    /// them for workspaces that the user put into the group, and keep them.
    ///
    /// Workspaces in ``opens`` and ``joins`` are not in its `opened` yet. They
    /// belong there once they are in the group.
    public var record: FollowedGroup
    /// The new name, or `nil` to leave the name as it is.
    public var name: String?
    /// The new icon, or `nil` to leave the icon as it is. `.some(nil)` stands
    /// for the default icon.
    public var icon: String??
    /// The new header workspace, or `nil` to leave the header as it is.
    ///
    /// It is a member already or one of ``joins``. A header in ``opens`` comes
    /// with the next plan after it was opened.
    public var header: String?
    /// The workspaces to open in the group, in the host's order.
    public var opens: [String]
    /// The workspaces that are open in no group and move into this one, in the
    /// host's order.
    public var joins: [String]
    /// The members that leave the group and stay open.
    public var leaves: [String]
    /// The members to close, because the host closed them.
    public var closes: [String]
    /// The order that all of the host's workspaces in the group should have afterwards.
    public var order: [String]

    /// Whether a workspace leaves the group or closes.
    public var removesAnything: Bool { !leaves.isEmpty || !closes.isEmpty }

    /// Works out what has to change.
    ///
    /// Nothing changes, not even the record, until a list on this connection had
    /// the group or a workspace that the record knows. A host that came back
    /// without its session sends a list with neither.
    ///
    /// Nothing changes either when the list could make the record larger than
    /// ``FollowedGroup/fitsLimits`` allows. Taking a part of such a list could
    /// close, reopen or lose a workspace.
    ///
    /// - Parameters:
    ///   - record: What the group last got from the host.
    ///   - list: What the host lists now.
    ///   - view: What is open here now.
    ///   - hasSeenGroup: Whether ``HostGroupList/knows(_:)`` was true for an
    ///     earlier list on this connection. This list may be the first one.
    public init(record: FollowedGroup, list: HostGroupList, view: FollowedGroupView, hasSeenGroup: Bool) {
        self.record = record
        opens = []
        joins = []
        leaves = []
        closes = []
        let members = Self.firstOfEach(view.members) { $0 }
        order = members

        guard hasSeenGroup || list.knows(record) else { return }
        let listed = Set(list.workspaces.map(\.id))

        // Without the group, a workspace that names it changes nothing.
        let hostMembers = list.group == nil
            ? [] : Self.firstOfEach(list.workspaces.filter { $0.groupID == record.groupID }, by: \.id)
        guard Self.fits(hostMembers.map(\.id), header: list.group?.header, in: record) else { return }
        settleMembers(
            members, hostMembers: Set(hostMembers.map(\.id)), listed: listed,
            releasing: view.releasing, groupIsListed: list.group != nil
        )
        // The last order stays in the record while the group is missing. The next
        // list with the group is compared with it.
        guard let group = list.group else { return }

        addWorkspaces(from: hostMembers, view: view)
        takeDetails(of: group, members: members, hostMembers: hostMembers.map(\.id))
        arrange(hostOrder: hostMembers.map(\.id))
    }

    /// Whether the record stays small enough, whatever becomes of these workspaces.
    ///
    /// Each one is stored in the order, and once more as opened or dismissed,
    /// also if it still has to open. What the record has already stays in it at
    /// most once.
    private static func fits(_ hostMembers: [String], header: String?, in record: FollowedGroup) -> Bool {
        let count = 2 * hostMembers.count + record.opened.count + record.dismissed.count
        return count <= FollowedGroup.maximumIDCount
            && (hostMembers + [header].compactMap { $0 }).allSatisfy { $0.utf8.count <= FollowedGroup.maximumIDLength }
    }

    /// Sorts out the workspaces that are in the local group or were opened in it.
    private mutating func settleMembers(
        _ members: [String], hostMembers: Set<String>, listed: Set<String>,
        releasing: Set<String>, groupIsListed: Bool
    ) {
        for id in members {
            // A workspace that was closed here and is a member again was brought back.
            let isFollowed = record.opened.contains(id) || record.dismissed.contains(id)
            if hostMembers.contains(id) {
                record.opened.insert(id)
                record.dismissed.remove(id)
            } else if !listed.contains(id), isFollowed {
                closes.append(id)
                record.opened.remove(id)
                record.dismissed.remove(id)
            } else if groupIsListed, record.opened.contains(id) {
                leaves.append(id)
                record.opened.remove(id)
                record.dismissed.remove(id)
            }
            // Anything else was put into the group here, and is the user's own.
        }
        for id in record.opened.subtracting(members) {
            record.opened.remove(id)
            // The user closed it or moved it out. That counts even if the host has closed it since, because
            // it can come back there under the same ID.
            if !releasing.contains(id) { record.dismissed.insert(id) }
        }
        let removed = Set(leaves + closes)
        order = members.filter { !removed.contains($0) }
    }

    /// Finds the host's workspaces that are missing from the local group.
    private mutating func addWorkspaces(from hostMembers: [HostGroupList.Workspace], view: FollowedGroupView) {
        let settled = record.dismissed.union(view.members).union(view.releasing)
        for workspace in hostMembers where !settled.contains(workspace.id) {
            if view.elsewhere.contains(workspace.id) {
                // The user has it in another place. Without this it would open
                // here by itself after the user closed it there.
                record.dismissed.insert(workspace.id)
            } else if view.joinable.contains(workspace.id) {
                joins.append(workspace.id)
            } else if workspace.hasTerminals {
                opens.append(workspace.id)
            }
        }
    }

    /// Takes over the name, icon and header if the host changed them.
    private mutating func takeDetails(of group: HostGroupList.Group, members: [String], hostMembers: [String]) {
        if group.name != record.name {
            name = group.name
            record.name = group.name
        }
        if group.icon != record.icon {
            icon = .some(group.icon)
            record.icon = group.icon
        }
        if let newHeader = group.header, newHeader != record.header, hostMembers.contains(newHeader),
           members.contains(newHeader) || joins.contains(newHeader) {
            header = newHeader
            record.header = newHeader
        }
    }

    /// Works out the order, with the new workspaces in it.
    ///
    /// The local order can differ from the host's, because the user changed it
    /// or because of pinned workspaces. So it gives way only when the host's
    /// order differs from the host's last one.
    private mutating func arrange(hostOrder: [String]) {
        let kept = Set(order).intersection(hostOrder)
        let compared = kept.intersection(record.order)
        if hostOrder.filter(compared.contains) != record.order.filter(compared.contains) {
            // Workspaces that the user added keep their places.
            var next = hostOrder.filter(kept.contains).makeIterator()
            order = order.map { kept.contains($0) ? next.next() ?? $0 : $0 }
        }
        record.order = hostOrder

        // A new workspace goes behind the one before it in the host's order. Without one, it goes ahead of the
        // first one there is, or to the end of a group that has none of the host's. The host decides how many
        // there are, so this goes through them only once.
        let added = Set(opens + joins)
        var ahead: [String] = []
        var behind: [String: [String]] = [:]
        var last: String?
        for id in hostOrder {
            if kept.contains(id) {
                last = id
            } else if added.contains(id) {
                if let last { behind[last, default: []].append(id) } else { ahead.append(id) }
            }
        }
        guard let first = hostOrder.first(where: kept.contains) else {
            order += ahead
            return
        }
        order = order.flatMap { id in (id == first ? ahead : []) + [id] + (behind[id] ?? []) }
    }

    /// The items without the ones whose ID came before.
    private static func firstOfEach<Item>(_ items: [Item], by id: (Item) -> String) -> [Item] {
        var seen: Set<String> = []
        return items.filter { seen.insert(id($0)).inserted }
    }
}
