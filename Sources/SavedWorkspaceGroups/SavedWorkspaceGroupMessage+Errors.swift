import CmuxWorkspaces
import Foundation

extension SavedWorkspaceGroupMessage {
    /// Explains why Save Group saved nothing.
    init(saveError error: any Error) {
        title = String(localized: "savedWorkspaceGroups.save.error.title", defaultValue: "The group wasn't saved")
        switch error as? SavedWorkspaceGroupError {
        case .alreadyInProgress:
            text = Self.inProgressText
        case .groupNotFound:
            text = String(
                localized: "savedWorkspaceGroups.save.error.notFound",
                defaultValue: "This group is no longer in the window."
            )
        case .nothingToSave:
            text = String(
                localized: "savedWorkspaceGroups.save.error.nothingToSave",
                defaultValue: "None of this group's workspaces can be saved."
            )
        case .groupIsEmpty:
            text = String(
                localized: "savedWorkspaceGroups.save.error.empty",
                defaultValue: "This group has no open workspaces, so its earlier saved copy was kept."
            )
        case .tooManyWorkspaces(let limit):
            let limit = limit.formatted()
            text = String(
                localized: "savedWorkspaceGroups.save.error.tooMany",
                defaultValue: "A saved group can't have more than \(limit) workspaces, and this one would. Move some workspaces out of the group, then try again."
            )
        case .tooManyTabs(let limit):
            let limit = limit.formatted()
            text = String(
                localized: "savedWorkspaceGroups.save.error.tooManyTabs",
                defaultValue: "A workspace in a saved group can't have more than \(limit) tabs, and one in this group does. Close some of its tabs or move them to another workspace, then try again."
            )
        case .storage(.unreadable), .storage(.readFailed), .storage(.newerFormat):
            text = String(
                localized: "savedWorkspaceGroups.save.error.earlierCopy",
                defaultValue: "An earlier saved copy of this group can't be read. Choose File > Open Saved Workspace Group, delete the copy that can't be read, then try again."
            )
        // Saving throws neither of the first two.
        case .needsConfirmation, .changedWhileSaving,
             .storage(.notFound), .storage(.changed), .storage(.writeFailed), .storage(.listFailed), nil:
            let reason = Self.reason(for: error)
            text = String(
                localized: "savedWorkspaceGroups.save.error.write",
                defaultValue: "Check that your disk isn't full, then try again.\n\n\(reason)"
            )
        }
    }

    /// Explains why a group did not close, or returns `nil` when the caller has to ask first.
    init?(closeError error: any Error) {
        switch error as? SavedWorkspaceGroupError {
        case .needsConfirmation:
            return nil
        case .alreadyInProgress:
            text = Self.inProgressText
        case .groupNotFound:
            text = String(
                localized: "savedWorkspaceGroups.close.error.notFound",
                defaultValue: "This group is no longer in the window. Nothing was closed."
            )
        case .nothingToSave, .groupIsEmpty:
            text = String(
                localized: "savedWorkspaceGroups.close.error.nothingToSave",
                defaultValue: "None of this group's workspaces can be saved, so nothing was closed. To close the group without saving it, right-click it in the sidebar and choose Delete Group."
            )
        case .tooManyWorkspaces(let limit):
            let limit = limit.formatted()
            text = String(
                localized: "savedWorkspaceGroups.close.error.tooMany",
                defaultValue: "A saved group can't have more than \(limit) workspaces, and this one would. Nothing was closed. Move some workspaces out of the group, then try again."
            )
        case .tooManyTabs(let limit):
            let limit = limit.formatted()
            text = String(
                localized: "savedWorkspaceGroups.close.error.tooManyTabs",
                defaultValue: "A workspace in a saved group can't have more than \(limit) tabs, and one in this group does. Nothing was closed. Close some of its tabs or move them to another workspace, then try again."
            )
        case .changedWhileSaving:
            text = String(
                localized: "savedWorkspaceGroups.close.error.changed",
                defaultValue: "The group kept changing while it was being saved, so nothing was closed. Try again."
            )
        case .storage(.unreadable), .storage(.readFailed), .storage(.newerFormat):
            text = String(
                localized: "savedWorkspaceGroups.close.error.earlierCopy",
                defaultValue: "An earlier saved copy of this group can't be read, so nothing was closed. Choose File > Open Saved Workspace Group, delete the copy that can't be read, then try again."
            )
        case .storage(.notFound), .storage(.changed), .storage(.writeFailed), .storage(.listFailed), nil:
            let reason = Self.reason(for: error)
            text = String(
                localized: "savedWorkspaceGroups.close.error.write",
                defaultValue: "The group couldn't be saved, so nothing was closed. Check that your disk isn't full, then try again.\n\n\(reason)"
            )
        }
        title = String(localized: "savedWorkspaceGroups.close.error.title", defaultValue: "The group didn't close")
    }

    /// Explains why nothing opened.
    init(openError error: any Error) {
        title = String(localized: "savedWorkspaceGroups.open.error.title", defaultValue: "Nothing was opened")
        switch error as? SavedWorkspaceGroupError {
        case .tooManyWorkspaces(let limit):
            let limit = limit.formatted()
            text = String(
                localized: "savedWorkspaceGroups.open.error.tooMany",
                defaultValue: "One window can't hold that many workspaces. The limit is \(limit). Everything is still saved. Close some workspaces in that window or open fewer groups at once. A group that isn't open yet can also open in a new window."
            )
        case .alreadyInProgress:
            text = Self.inProgressText
        case .groupNotFound, .storage(.notFound):
            text = String(
                localized: "savedWorkspaceGroups.open.error.notFound",
                defaultValue: "A group you chose is no longer saved. Choose from the updated list."
            )
        case .storage(.unreadable), .storage(.readFailed), .storage(.newerFormat):
            text = String(
                localized: "savedWorkspaceGroups.open.error.unreadable",
                defaultValue: "A group you chose can't be read. It may be damaged, or saved by a newer version of the app. It is still saved."
            )
        default:
            let reason = Self.reason(for: error)
            text = String(
                localized: "savedWorkspaceGroups.open.error.other",
                defaultValue: "Everything is still saved. Try again.\n\n\(reason)"
            )
        }
    }

    /// Explains why the picker did not delete a saved group.
    init(deleteError error: any Error) {
        title = String(
            localized: "savedWorkspaceGroups.delete.error.title",
            defaultValue: "A saved group wasn't deleted"
        )
        if case .alreadyInProgress = error as? SavedWorkspaceGroupError {
            text = Self.inProgressText
        } else {
            let reason = Self.reason(for: error)
            text = String(
                localized: "savedWorkspaceGroups.delete.error.other",
                defaultValue: "It is still saved. Try again.\n\n\(reason)"
            )
        }
    }

    /// Explains why Delete Group closed and deleted nothing.
    init(deleteGroupError error: any Error) {
        title = String(
            localized: "savedWorkspaceGroups.deleteGroup.error.title",
            defaultValue: "The group wasn't deleted"
        )
        if case .alreadyInProgress = error as? SavedWorkspaceGroupError {
            text = Self.inProgressText
        } else {
            text = Self.reason(for: error)
        }
    }

    /// Says that Delete Group closed the workspaces, but the saved copy is still there.
    ///
    /// - Parameter error: Why the copy could not be deleted, or `nil` if it was not tried.
    init(copyLeftByDeleteGroup error: SavedWorkspaceGroupError?) {
        title = String(
            localized: "savedWorkspaceGroups.delete.error.title",
            defaultValue: "A saved group wasn't deleted"
        )
        let advice = String(
            localized: "savedWorkspaceGroups.deleteGroup.error.copyLeft",
            defaultValue: "The workspaces are closed, but the saved copy wasn't deleted. To delete it, choose File > Open Saved Workspace Group, select the group, and click Delete."
        )
        if case .storage(.writeFailed(let reason)) = error {
            text = "\(advice)\n\n\(reason)"
        } else {
            text = advice
        }
    }

    /// Explains why the picker has no list.
    init(listError error: any Error) {
        let reason = Self.reason(for: error)
        title = String(
            localized: "savedWorkspaceGroups.list.error.title",
            defaultValue: "The saved groups can't be shown"
        )
        text = String(
            localized: "savedWorkspaceGroups.list.error.text",
            defaultValue: "The folder that holds them couldn't be read. This error didn't change any saved group. Close this window and open it again to retry.\n\n\(reason)"
        )
    }

    /// Also the socket's text.
    static var inProgressText: String {
        String(
            localized: "savedWorkspaceGroups.error.busy",
            defaultValue: "The group is being saved, opened, closed or deleted right now. Try again in a moment."
        )
    }

    private static func reason(for error: any Error) -> String {
        switch error as? SavedWorkspaceGroupError {
        case .storage(.writeFailed(let reason)), .storage(.listFailed(let reason)): reason
        default: error.localizedDescription
        }
    }
}
