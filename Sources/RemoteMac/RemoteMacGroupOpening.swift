import Foundation

/// Fork: how opening a host's group went.
struct RemoteMacGroupOpening: Equatable {
    /// The local group, or nil when the user closed or ungrouped it while its workspaces were opening.
    let groupID: UUID?
    /// The names of the workspaces that didn't open, cleaned for display, in the host's order.
    let failed: [String]
}
