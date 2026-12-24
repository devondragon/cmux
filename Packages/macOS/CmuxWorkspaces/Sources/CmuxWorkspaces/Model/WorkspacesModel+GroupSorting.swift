import Foundation

// Fork: "Keep Sorted by Name" for workspace groups.
extension WorkspacesModel {
    /// Keeps the order that a restored window came back with.
    public func acceptRestoredWorkspaceGroupOrder() {}

    /// Sorts every group that keeps itself sorted the next time the order is normalized.
    public func sortKeptWorkspaceGroupsOnNextNormalization() {}
}
