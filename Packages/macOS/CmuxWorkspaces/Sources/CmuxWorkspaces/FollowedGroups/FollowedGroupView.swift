/// Where the host's workspaces are open on this Mac.
///
/// All IDs are the ones that the host uses. Local workspaces are left out.
public struct FollowedGroupView: Equatable, Sendable {
    /// The host's workspaces in the local group, in its order.
    public let members: [String]
    /// The host's workspaces that are open in the same window, in no group.
    public let joinable: Set<String>
    /// The host's workspaces that are open in another group or window.
    public let elsewhere: Set<String>

    /// Creates a view.
    ///
    /// - Parameters:
    ///   - members: The host's workspaces in the local group, in its order.
    ///   - joinable: The ones that are open in the same window, in no group.
    ///   - elsewhere: The ones that are open in another group or window.
    public init(members: [String], joinable: Set<String> = [], elsewhere: Set<String> = []) {
        self.members = members
        self.joinable = joinable
        self.elsewhere = elsewhere
    }
}
