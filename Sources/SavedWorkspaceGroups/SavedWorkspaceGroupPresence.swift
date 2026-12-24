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
    /// for each group that was open at the last ``update(open:)``.
    private var seenStableIds: [UUID: Set<UUID>] = [:]

    /// - Parameter savedIds: The groups that have a copy now.
    init(savedIds: Set<UUID>) {
        self.savedIds = savedIds
    }

    /// Records the members of every open group that is saved and does not ignore its copy.
    ///
    /// A workspace that left stays recorded until its group ends.
    ///
    /// - Parameter open: The stable ids of the members of each open group, in
    ///   all windows together. Leave out groups that ignore their copy. Groups
    ///   without a copy are skipped.
    /// - Returns: The groups that were open at the last call and are not any more. Their record is forgotten.
    mutating func update(open: [UUID: Set<UUID>]) -> Set<UUID> {
        let openAndSaved = open.filter { savedIds.contains($0.key) }
        let ended = Set(seenStableIds.keys).subtracting(openAndSaved.keys)
        seenStableIds = openAndSaved.reduce(into: [:]) { seen, group in
            seen[group.key] = group.value.union(seenStableIds[group.key] ?? [])
        }
        return ended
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

    /// Notes that a group's copy was deleted. What was seen in the group is forgotten.
    mutating func didDelete(_ id: UUID) {
        savedIds.remove(id)
        writtenSinceLaunch.remove(id)
        seenStableIds[id] = nil
    }
}
