/// What another Mac last sent about one of its groups and about all its workspaces.
public struct HostGroupList: Equatable, Sendable {
    /// The group as the host describes it.
    public struct Group: Equatable, Sendable {
        /// The group's name.
        public let name: String
        /// The group's icon, or `nil` for the default icon.
        public let icon: String?
        /// The ID of the group's header workspace, if the host named one.
        public let header: String?

        /// Creates the description of a group.
        ///
        /// - Parameters:
        ///   - name: The group's name.
        ///   - icon: The group's icon, or `nil` for the default icon.
        ///   - header: The ID of the group's header workspace.
        public init(name: String, icon: String? = nil, header: String? = nil) {
            self.name = name
            self.icon = icon
            self.header = header
        }
    }

    /// One of the host's workspaces, in the group or not.
    public struct Workspace: Equatable, Sendable {
        /// The ID that the host uses for the workspace.
        public let id: String
        /// The ID of the group that the workspace says it is in, if any.
        public let groupID: String?
        /// Whether the workspace has a terminal. Opening one without a terminal
        /// would make a terminal on the host.
        public let hasTerminals: Bool

        /// Creates the description of a workspace.
        ///
        /// - Parameters:
        ///   - id: The ID that the host uses for the workspace.
        ///   - groupID: The ID of the group that the workspace is in.
        ///   - hasTerminals: Whether the workspace has a terminal.
        public init(id: String, groupID: String?, hasTerminals: Bool) {
            self.id = id
            self.groupID = groupID
            self.hasTerminals = hasTerminals
        }
    }

    /// The followed group, or `nil` when the host doesn't list it.
    public let group: Group?
    /// All workspaces of the host, in its order.
    public let workspaces: [Workspace]

    /// Creates a list.
    ///
    /// - Parameters:
    ///   - group: The followed group, or `nil` when the host doesn't list it.
    ///   - workspaces: All workspaces of the host, in its order.
    public init(group: Group?, workspaces: [Workspace]) {
        self.group = group
        self.workspaces = workspaces
    }

    /// Whether the list has the followed group, or a workspace that the group's
    /// record knows.
    ///
    /// A host that came back without its session sends a list with neither, and
    /// such a list must close nothing.
    ///
    /// - Parameter record: What the group last got from the host.
    public func knows(_ record: FollowedGroup) -> Bool {
        guard group == nil else { return true }
        return workspaces.contains { workspace in
            record.opened.contains(workspace.id) || record.dismissed.contains(workspace.id)
                || record.order.contains(workspace.id)
        }
    }
}
