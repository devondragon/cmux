import CMUXMobileCore
import CmuxRemoteMac
import CmuxWorkspaces
import Foundation

extension HostGroupList {
    /// Fork: reads what a paired host sent last. Its names and icons aren't trusted.
    ///
    /// The group's ID, name and icon are saved with the group here, so none of them is longer than it can be: the ID
    /// of a real group is a UUID, the cleaner cuts the name, and only the name of a known symbol is an icon.
    @MainActor
    init(groupID: String, mirror: MobileStateSyncMirror) {
        self.init(
            group: mirror.groups.orderedRecords.first { $0.id == groupID && UUID(uuidString: groupID) != nil }.map {
                Group(
                    // Empty when there is nothing to see. The local group then keeps a name of its own.
                    name: RemoteMacNameCleaner.workspaces.clean($0.name),
                    icon: RenderableSystemSymbol.normalized($0.iconSymbol),
                    header: $0.anchorWorkspaceID
                )
            },
            workspaces: mirror.workspaces.orderedRecords.map {
                Workspace(id: $0.id, groupID: $0.groupID, hasTerminals: !$0.terminals.isEmpty)
            }
        )
    }
}
