/// What has to open for one saved group.
@MainActor
struct SavedWorkspaceGroupOpenPlan {
    /// The group as it was read from disk.
    let copy: SavedSidebarGroup
    /// The group with only the workspaces that are not open yet, ready to open.
    let contents: SessionTabManagerSnapshot
    /// The window that already has the group.
    let openIn: TabManager?

    /// Whether the group is not open, but every one of its workspaces is.
    var isOpenElsewhere: Bool {
        contents.workspaces.isEmpty && !copy.snapshot.tabManager.workspaces.isEmpty
    }
}
