import CmuxControlSocket
import CmuxWorkspaces
import Foundation

/// Messages here never name a group, workspace, tab or file. Those go in `data`.
extension SavedWorkspaceGroupSocketHandler {
    var savedGroupNotFound: ControlCallResult {
        .err(
            code: "not_found",
            message: String(
                localized: "socket.savedWorkspaceGroups.savedGroupNotFound",
                defaultValue: "No saved group has that ID or name."
            ),
            data: nil
        )
    }

    func ambiguousName(ids: [UUID]) -> ControlCallResult {
        .err(
            code: "ambiguous_name",
            message: String(
                localized: "socket.savedWorkspaceGroups.ambiguousName",
                defaultValue: "More than one saved group has that name. Use an ID instead."
            ),
            data: .object(["ids": .array(ids.map { .string($0.uuidString) })])
        )
    }

    /// Uses the app's texts, except the one that ends with the system's reason.
    func saveFailure(_ error: any Error) -> ControlCallResult {
        let text = SavedWorkspaceGroupMessage(saveError: error).text
        switch error as? SavedWorkspaceGroupError {
        case .groupNotFound:
            return .err(
                code: "not_found",
                message: String(
                    localized: "socket.savedWorkspaceGroups.save.groupNotFound",
                    defaultValue: "No open group has that ID."
                ),
                data: nil
            )
        case .nothingToSave, .groupIsEmpty:
            return .err(code: "nothing_to_save", message: text, data: nil)
        case .tooManyWorkspaces:
            return .err(code: "too_many_workspaces", message: text, data: nil)
        case .tooManyTabs:
            return .err(code: "too_many_tabs", message: text, data: nil)
        case .alreadyInProgress:
            return inProgress
        case .storage(.unreadable), .storage(.readFailed), .storage(.newerFormat):
            return storageFailure(text)
        // Saving throws neither of the first two.
        case .needsConfirmation, .changedWhileSaving,
             .storage(.notFound), .storage(.changed), .storage(.writeFailed), .storage(.listFailed), nil:
            return storageFailure(String(
                localized: "socket.savedWorkspaceGroups.save.failed",
                defaultValue: "The group couldn't be saved. Check that your disk isn't full, then try again."
            ), reason: error)
        }
    }

    func closeFailure(_ error: any Error) -> ControlCallResult {
        switch error as? SavedWorkspaceGroupError {
        case .groupNotFound:
            return .err(
                code: "not_found",
                message: String(
                    localized: "socket.savedWorkspaceGroups.groupNotFound",
                    defaultValue: "No open group has that ID. Nothing was closed."
                ),
                data: nil
            )
        case .nothingToSave, .groupIsEmpty:
            return .err(
                code: "nothing_to_save",
                message: String(
                    localized: "socket.savedWorkspaceGroups.nothingToSave",
                    defaultValue: "None of this group's workspaces can be saved, so nothing was closed."
                ),
                data: nil
            )
        case .needsConfirmation(let review):
            return .err(
                code: "needs_confirmation",
                message: String(
                    localized: "socket.savedWorkspaceGroups.needsConfirmation",
                    defaultValue: "Closing this group would stop work in progress or lose something, so nothing was closed."
                ),
                data: details(of: review)
            )
        case .tooManyWorkspaces(let limit):
            let limit = limit.formatted()
            return .err(
                code: "too_many_workspaces",
                message: String(
                    localized: "savedWorkspaceGroups.close.error.tooMany",
                    defaultValue: "A saved group can't have more than \(limit) workspaces, and this one would. Nothing was closed. Move some workspaces out of the group, then try again."
                ),
                data: nil
            )
        case .tooManyTabs(let limit):
            let limit = limit.formatted()
            return .err(
                code: "too_many_tabs",
                message: String(
                    localized: "savedWorkspaceGroups.close.error.tooManyTabs",
                    defaultValue: "A workspace in a saved group can't have more than \(limit) tabs, and one in this group does. Nothing was closed. Close some of its tabs or move them to another workspace, then try again."
                ),
                data: nil
            )
        case .changedWhileSaving:
            return .err(
                code: "changed_while_saving",
                message: String(
                    localized: "savedWorkspaceGroups.close.error.changed",
                    defaultValue: "The group kept changing while it was being saved, so nothing was closed. Try again."
                ),
                data: nil
            )
        case .alreadyInProgress:
            return inProgress
        case .storage(.unreadable), .storage(.readFailed), .storage(.newerFormat):
            return storageFailure(String(
                localized: "socket.savedWorkspaceGroups.earlierCopy",
                defaultValue: "An earlier saved copy of this group can't be read, so nothing was closed. Delete that saved copy, then try again."
            ))
        case .storage(.notFound), .storage(.changed), .storage(.writeFailed), .storage(.listFailed), nil:
            return storageFailure(String(
                localized: "socket.savedWorkspaceGroups.saveFailed",
                defaultValue: "The group couldn't be saved, so nothing was closed. Check that your disk isn't full, then try again."
            ), reason: error)
        }
    }

    func openFailure(_ error: any Error) -> ControlCallResult {
        switch error as? SavedWorkspaceGroupError {
        case .groupNotFound, .storage(.notFound):
            return savedGroupNotFound
        case .alreadyInProgress:
            return inProgress
        case .tooManyWorkspaces(let limit):
            let limit = limit.formatted()
            return .err(
                code: "too_many_workspaces",
                message: String(
                    localized: "savedWorkspaceGroups.open.error.tooMany",
                    defaultValue: "One window can't hold that many workspaces. The limit is \(limit). Everything is still saved. Close some workspaces in that window or open fewer groups at once. A group that isn't open yet can also open in a new window."
                ),
                data: nil
            )
        case .storage(.unreadable), .storage(.readFailed), .storage(.newerFormat):
            return storageFailure(String(
                localized: "socket.savedWorkspaceGroups.unreadable",
                defaultValue: "The saved group can't be read. It may be damaged, or saved by a newer version of the app. It is still saved."
            ))
        default:
            return storageFailure(String(
                localized: "socket.savedWorkspaceGroups.openFailed", defaultValue: "The group didn't open. It is still saved. Try again."
            ), reason: error)
        }
    }

    func deleteFailure(_ error: any Error) -> ControlCallResult {
        switch error as? SavedWorkspaceGroupError {
        case .groupNotFound, .storage(.notFound):
            return savedGroupNotFound
        case .alreadyInProgress:
            return inProgress
        default:
            return storageFailure(String(
                localized: "socket.savedWorkspaceGroups.deleteFailed", defaultValue: "The saved group wasn't deleted. Try again."
            ), reason: error)
        }
    }

    func listFailure(_ error: any Error) -> ControlCallResult {
        storageFailure(String(
            localized: "socket.savedWorkspaceGroups.listFailed",
            defaultValue: "The folder with the saved groups couldn't be read. This error didn't change any saved group."
        ), reason: error)
    }

    private var inProgress: ControlCallResult {
        .err(
            code: "in_progress",
            message: SavedWorkspaceGroupMessage.inProgressText,
            data: nil
        )
    }

    /// The system's reason goes in `data`, not in the message, because it can
    /// name a file and the CLI's error reports include the message.
    private func storageFailure(_ message: String, reason error: (any Error)? = nil) -> ControlCallResult {
        let reason: String? = switch error as? SavedWorkspaceGroupError {
        case .storage(.writeFailed(let reason)), .storage(.listFailed(let reason)): reason
        default: error?.localizedDescription
        }
        return .err(
            code: "storage_error", message: message, data: reason.map { .object(["reason": .string($0)]) }
        )
    }

    private func details(of review: SavedWorkspaceGroupCloseReview) -> JSONValue {
        .object([
            "busy": .array(review.busy.map { item in
                .object([
                    "workspace_id": .string(item.workspaceId.uuidString),
                    "surface_id": .string(item.panelId.uuidString),
                    "workspace_title": .string(item.workspaceTitle),
                    "tab_title": .string(item.tabTitle),
                ])
            }),
            "unsavable": .array(review.unsavable.map { workspace in
                .object([
                    "workspace_id": .string(workspace.workspaceId.uuidString),
                    "title": .string(workspace.title),
                ])
            }),
        ])
    }
}
