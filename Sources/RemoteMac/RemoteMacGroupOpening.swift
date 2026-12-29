import Foundation

/// Fork: how opening a host's group went.
struct RemoteMacGroupOpening: Equatable {
    /// The local group, or nil when no workspace opened, or when the user closed or ungrouped it meanwhile.
    let groupID: UUID?
    /// The names of the workspaces that didn't open, cleaned for display, in the host's order.
    let failed: [String]
    /// How many workspaces a window can hold, if some didn't open because the window was full.
    var windowLimit: Int?
}
