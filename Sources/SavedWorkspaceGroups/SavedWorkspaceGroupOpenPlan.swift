/// What has to open for one saved group.
@MainActor
struct SavedWorkspaceGroupOpenPlan {
    /// The group as it was read from disk.
    let copy: SavedSidebarGroup
    /// The group with only the workspaces that have to open, ready to open.
    var contents: SessionTabManagerSnapshot
    /// The window that already has the group.
    let openIn: TabManager?
    /// The positions in ``copy`` of workspaces that stay closed on purpose: the
    /// user closed them, or the open group ignores its copy.
    let skippedIndices: Set<Int>

    /// Whether the group is not open, but every one of its workspaces is.
    var isOpenElsewhere: Bool {
        contents.workspaces.isEmpty && !copy.snapshot.tabManager.workspaces.isEmpty
    }
}
