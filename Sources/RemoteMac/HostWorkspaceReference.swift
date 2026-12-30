/// Fork: a workspace of a paired host, as a workspace here remembers what it was opened as.
///
/// It is saved with the workspace. The Cloud binding can't be used for this, because it is only for machines that
/// run cmux-tui, and it is cleared for other Macs.
struct HostWorkspaceReference: Codable, Hashable, Sendable {
    /// The host, as in `FollowedGroup.hostID`.
    let hostID: String
    /// The ID that the host uses for the workspace.
    let workspaceID: String
}
