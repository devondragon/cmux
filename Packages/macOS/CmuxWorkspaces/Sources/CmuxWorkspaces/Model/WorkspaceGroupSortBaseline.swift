import Foundation

/// Fork: what a group with "Keep Sorted by Name" looked like when its order was
/// last settled.
///
/// The model settles the order after many kinds of changes. Comparing with this
/// value tells the ones that sort the group again (a workspace joined, a custom
/// name or a pin changed, another workspace became the header) from the others,
/// such as a live title or a move of the whole group.
struct WorkspaceGroupSortBaseline {
    /// The properties of a member that decide its place.
    struct Member: Equatable {
        let isPinned: Bool
        let customTitle: String?
    }

    /// The group's header.
    let anchorId: UUID
    /// The other members by workspace id.
    var members: [UUID: Member]

    /// Whether the group has to be sorted to get from this state to `current`.
    /// A member that left is no reason, because the others stay in order.
    func needsSorting(for current: Self) -> Bool {
        anchorId != current.anchorId
            || current.members.contains { id, member in members[id] != member }
    }
}
