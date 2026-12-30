import CmuxWorkspaces

extension FollowedGroup {
    /// Fork: says about these workspaces again what the record of a saved copy says.
    ///
    /// A saved group that is open but empty keeps its last workspaces in the copy, although the open group's
    /// record has forgotten the ones that the host closed. Without this, they would count as the user's own when
    /// they open again, and never close.
    ///
    /// - Parameters:
    ///   - workspaces: The workspaces of the copy.
    ///   - copy: What the copy follows.
    mutating func remember(_ workspaces: [SessionWorkspaceSnapshot], from copy: FollowedGroup?) {
        guard let copy, followsSameGroup(as: copy) else { return }
        let ids = workspaces.flatMap { $0.surfaceProjections ?? [] }.hostWorkspaces(on: hostID)
        opened = opened.subtracting(ids).union(copy.opened.intersection(ids))
        dismissed = dismissed.subtracting(ids).union(copy.dismissed.intersection(ids))
    }
}
