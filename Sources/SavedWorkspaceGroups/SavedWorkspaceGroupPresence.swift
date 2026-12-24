import Foundation

/// Which groups have a saved copy, and what was seen open in them since launch.
///
/// A workspace leaves a copy only if it was seen open in the group and is not
/// in it any more. This remembers what was seen.
struct SavedWorkspaceGroupPresence {
    /// The groups that have a saved copy, whether or not it can be read.
    private(set) var savedIds: Set<UUID>
    /// The groups whose copy was written since this launch.
    private(set) var writtenSinceLaunch: Set<UUID> = []
    /// The stable ids of every workspace seen in each open group. It has a key
    /// for each group that was open at the last ``update(open:ignoringTheirCopy:)``.
    private var seenStableIds: [UUID: Set<UUID>] = [:]
    /// The groups that ignored their copy at the last ``update(open:ignoringTheirCopy:)``.
    private var idsIgnoringTheirCopy: Set<UUID> = []

    /// - Parameter savedIds: The groups that have a copy now.
    init(savedIds: Set<UUID>) {
        self.savedIds = savedIds
    }

    /// Records the members of every open group, whether or not it has a copy.
    ///
    /// A workspace that left stays recorded until its group ends. That covers
    /// one that closes while the group's first copy is being written.
    ///
    /// Call this before anything opens, closes or deletes a group, because an
    /// end between two calls is not seen. A workspace that came back blank needs
    /// its new id (``Workspace/takeFreshStableId()``) before the first call.
    /// Otherwise its saved id counts as departed, and the next save drops its
    /// good contents.
    ///
    /// - Parameters:
    ///   - open: The stable ids of the members of each open group, in all
    ///     windows together.
    ///   - ignoringTheirCopy: The open groups that ignore their copy. A group
    ///     that starts or stops doing so while it is open has not ended.
    /// - Returns: The groups that were open at the last call and are not any
    ///   more, that have a copy, and that did not ignore it at the last call.
    ///   The record of every group that ended is forgotten, returned or not.
    mutating func update(open: [UUID: Set<UUID>], ignoringTheirCopy: Set<UUID>) -> Set<UUID> {
        let ended = Set(seenStableIds.keys).subtracting(open.keys)
        let endedWithCopy = ended.intersection(savedIds).subtracting(idsIgnoringTheirCopy)
        seenStableIds = open.reduce(into: [:]) { seen, group in
            seen[group.key] = group.value.union(seenStableIds[group.key] ?? [])
        }
        idsIgnoringTheirCopy = ignoringTheirCopy
        return endedWithCopy
    }

    /// The workspaces that were seen in a group and are not in it any more.
    ///
    /// - Parameters:
    ///   - id: The group's id.
    ///   - openNow: The stable ids of the group's current members.
    func departed(from id: UUID, openNow: Set<UUID>) -> Set<UUID> {
        (seenStableIds[id] ?? []).subtracting(openNow)
    }

    /// Notes that a group's copy was written, so the group has one.
    mutating func didWrite(_ id: UUID) {
        savedIds.insert(id)
        writtenSinceLaunch.insert(id)
    }

    /// Notes that a group's copy was deleted. What was seen in the group stays
    /// recorded while it is open, because it can be saved again.
    mutating func didDelete(_ id: UUID) {
        savedIds.remove(id)
        writtenSinceLaunch.remove(id)
    }
}
