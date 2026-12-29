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
    /// The host's workspaces that another group here is about to let go.
    ///
    /// Such a workspace is open in another group on this Mac that follows the
    /// same host. That group opened it, and the host has taken it out of that
    /// group since. When the host moves a workspace from one followed group to
    /// another and the receiving group is planned first, this keeps it from
    /// counting as put elsewhere by the user. Once the other group let go, the
    /// workspace is in ``joinable`` if both groups are in the same window. In
    /// another window it is in ``elsewhere`` before and after that. An ID that
    /// is also in ``elsewhere`` counts as being there only.
    public let releasing: Set<String>

    /// Creates a view.
    ///
    /// - Parameters:
    ///   - members: The host's workspaces in the local group, in its order.
    ///   - joinable: The ones that are open in the same window, in no group.
    ///   - elsewhere: The ones that are open in another group or window.
    ///   - releasing: The ones that another followed group is about to let go.
    public init(
        members: [String],
        joinable: Set<String> = [],
        elsewhere: Set<String> = [],
        releasing: Set<String> = []
    ) {
        self.members = members
        self.joinable = joinable
        self.elsewhere = elsewhere
        self.releasing = releasing
    }
}
