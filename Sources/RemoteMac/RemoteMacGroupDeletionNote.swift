import CmuxSurfaceCatalogModel
import Foundation

/// Fork: what the Delete Group question says about work on other Macs, which goes on when the group closes here.
@MainActor
struct RemoteMacGroupDeletionNote {
    /// Nil when nothing of these workspaces goes on on another Mac.
    let text: String?

    /// - Parameters:
    ///   - workspaces: The workspaces that close.
    ///   - catalog: Knows what they show of other Macs.
    init(workspaces: [Workspace], catalog: SurfaceCatalog) {
        text = nil
    }
}
