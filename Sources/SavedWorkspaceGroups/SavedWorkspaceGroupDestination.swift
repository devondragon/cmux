/// Where a saved workspace group opens.
enum SavedWorkspaceGroupDestination {
    case newWindow
    /// An existing window. If it closes before the group is read, a new window opens instead.
    case window(TabManager)
}
