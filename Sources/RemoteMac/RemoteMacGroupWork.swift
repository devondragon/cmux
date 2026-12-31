import CmuxRemoteMac
import CmuxWorkspaces
import Foundation

/// Fork: one of a host's groups that is being opened or followed. The local group is made only once its first
/// workspace is open.
@MainActor
struct RemoteMacGroupWork {
    let host: RemoteMacID
    let provider: DeviceSurfaceProvider
    /// The window that has the group or will get it.
    var manager: TabManager
    /// The local group, once there is one.
    var group: UUID?
    /// What the group follows, as last stored with it.
    var record: FollowedGroup
    /// The host's last list from a connection that worked, with the names to show.
    var list: HostGroupList
    var names: [String: String] = [:]
    /// How far the last answer to a fetch went. A list that goes just as far has the workspaces and the groups
    /// from one moment.
    var fetched: DeviceLink.ListPosition?
    /// Whether ``list`` is such a list. Nothing leaves or closes because of another one.
    var isWhole = false
    /// The workspaces that were tried. None is tried twice.
    var tried: Set<String> = []
    var opened: Set<String> = []
    var failed: [String] = []
    /// How many workspaces a window can hold, once one didn't fit.
    var windowLimit: Int?
    /// Whether the user closed one of them before it got into the group.
    var wasClosedHere = false
}
