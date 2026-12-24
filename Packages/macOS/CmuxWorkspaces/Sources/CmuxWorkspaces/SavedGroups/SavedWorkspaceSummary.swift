/// What the saved workspace group list shows about one workspace of a group.
public struct SavedWorkspaceSummary: Sendable, Equatable {
    /// The workspace's name in the sidebar, or `nil` when it was saved without one.
    public let name: String?
    /// How many tabs the workspace has in all of its splits. Tabs in its Dock do not count.
    public let tabCount: Int

    /// Creates a summary.
    ///
    /// - Parameters:
    ///   - name: The workspace's name in the sidebar, or `nil` when it has none.
    ///   - tabCount: How many tabs the workspace has outside its Dock.
    public init(name: String?, tabCount: Int) {
        self.name = name
        self.tabCount = tabCount
    }
}
