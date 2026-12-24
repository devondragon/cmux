import CmuxSettings
import Foundation
@testable import CmuxControlSocket

@MainActor
final class FakeWorkspaceGroupSafetyContext: ControlCommandContext {
    var createdChildWorkspaceIDs: [UUID]?
    var createdExternalID: String?
    var createResolution: ControlWorkspaceGroupCreateResolution = .notCreated
    var ungroupedGroupIDs: [UUID] = []
    var removeGeneratedAnchor = false
    var deletedGroupIDs: [UUID] = []
    var deleteResult = 2
    /// Fork: the groups that have a saved copy.
    var savedGroupIDs: Set<UUID> = []
    /// Fork: thrown instead of deleting.
    var deleteError: ControlWorkspaceGroupInProgressError?

    func controlCreateWorkspaceGroup(
        routing: ControlRoutingSelectors,
        name: String,
        cwd: String?,
        childWorkspaceIDs: [UUID],
        externalID: String?
    ) -> ControlWorkspaceGroupCreateResolution {
        createdChildWorkspaceIDs = childWorkspaceIDs
        createdExternalID = externalID
        return createResolution
    }

    func controlUngroupWorkspaceGroup(
        routing: ControlRoutingSelectors,
        groupID: UUID,
        removeGeneratedAnchor: Bool
    ) -> ControlWorkspaceGroupUngroupResolution {
        ungroupedGroupIDs.append(groupID)
        self.removeGeneratedAnchor = removeGeneratedAnchor
        return .dissolved(keptWorkspaceCount: 2)
    }

    func controlDeleteWorkspaceGroup(
        routing: ControlRoutingSelectors,
        groupID: UUID
    ) throws(ControlWorkspaceGroupInProgressError) -> Int? {
        if let deleteError { throw deleteError }
        deletedGroupIDs.append(groupID)
        return deleteResult
    }

    func controlWorkspaceGroupIsSaved(routing: ControlRoutingSelectors, groupID: UUID) -> Bool {
        savedGroupIDs.contains(groupID)
    }
}
