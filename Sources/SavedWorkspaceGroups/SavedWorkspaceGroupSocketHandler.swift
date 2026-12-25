import CmuxControlSocket
import CmuxWorkspaces
import Foundation

/// Runs saved workspace group requests from the control socket and describes the outcome as JSON.
@MainActor
struct SavedWorkspaceGroupSocketHandler {
    let controller: SavedWorkspaceGroupController

    func run(_ command: SavedWorkspaceGroupSocketCommand) async -> ControlCallResult {
        switch command {
        case .save(let groupId, let manager):
            return await save(groupId, in: manager)
        case .close(let groupId, let manager, let force, let callerPanelId):
            return await close(groupId, in: manager, force: force, callerPanelId: callerPanelId)
        case .list:
            return await list()
        case .open(let savedGroup, let destination, let activate):
            return await open(savedGroup, destination: destination, activate: activate)
        case .delete(let savedGroup):
            return await delete(savedGroup)
        }
    }

    private func save(_ groupId: UUID, in manager: TabManager) async -> ControlCallResult {
        do {
            let result = try await controller.save(groupId: groupId, in: manager)
            return .ok(.object([
                "group_id": .string(result.groupId.uuidString),
                "saved_workspace_count": .int(Int64(result.savedWorkspaceCount)),
                "unsaved_workspaces": .array(result.unsavableTitles.map(JSONValue.string)),
            ]))
        } catch {
            return saveFailure(error)
        }
    }

    private func close(
        _ groupId: UUID, in manager: TabManager, force: Bool, callerPanelId: UUID?
    ) async -> ControlCallResult {
        do {
            let result = try await controller.close(
                groupId: groupId, in: manager, approval: force ? .force : .none, callerPanelId: callerPanelId
            )
            return .ok(.object([
                "group_id": .string(result.groupId.uuidString),
                "closed_workspace_count": .int(Int64(result.closedWorkspaceCount)),
                "closed_window": .bool(result.closedWindow),
            ]))
        } catch {
            return closeFailure(error)
        }
    }

    private func list() async -> ControlCallResult {
        do {
            let (listings, openIds) = try await controller.listingsWithOpenIds()
            let groups = listings.map { listing -> JSONValue in
                .object([
                    "id": .string(listing.id.uuidString),
                    "name": listing.name.map(JSONValue.string) ?? .null,
                    "workspace_count": listing.workspaceCount.map { .int(Int64($0)) } ?? .null,
                    // An unreadable file without a modification date has no date to report.
                    "saved_at": listing.savedAt == .distantPast
                        ? .null : .string(listing.savedAt.ISO8601Format()),
                    "readable": .bool(listing.isReadable),
                    // Also for an open group that does not follow this copy.
                    "open": .bool(openIds.contains(listing.id)),
                ])
            }
            return .ok(.object(["groups": .array(groups)]))
        } catch {
            return listFailure(error)
        }
    }

    private func open(
        _ savedGroup: String, destination: SavedWorkspaceGroupDestination, activate: Bool
    ) async -> ControlCallResult {
        await withSavedGroup(savedGroup) { id in
            do {
                let result = try await controller.open(ids: [id], destination: destination, activate: activate)
                return .ok(.object([
                    "group_id": .string(id.uuidString),
                    "opened": .bool(result.openedGroupIds.contains(id)),
                    // Opening never removes the copy. Scripts may still read this field.
                    "still_saved": .bool(true),
                    "open_outside_group": .bool(result.openOutsideGroupIds.contains(id)),
                    "missing_workspaces": .array(result.missingWorkspaceTitles.map(JSONValue.string)),
                ]))
            } catch {
                return openFailure(error)
            }
        }
    }

    private func delete(_ savedGroup: String) async -> ControlCallResult {
        await withSavedGroup(savedGroup) { id in
            do {
                try await controller.delete(id: id)
                return .ok(.object(["group_id": .string(id.uuidString)]))
            } catch {
                return deleteFailure(error)
            }
        }
    }

    /// Runs `body` with the group that `savedGroup` names: an ID, or a whole name in any case.
    private func withSavedGroup(
        _ savedGroup: String, _ body: (UUID) async -> ControlCallResult
    ) async -> ControlCallResult {
        // An ID names its file, so there is no need to read every group.
        if let id = UUID(uuidString: savedGroup), await controller.isSaved(id: id) {
            return await body(id)
        }
        let listings: [SavedWorkspaceGroupListing]
        do {
            listings = try await controller.listings()
        } catch {
            return listFailure(error)
        }
        let matches = listings.filter { $0.name?.compare(savedGroup, options: .caseInsensitive) == .orderedSame }
        switch matches.count {
        case 0: return savedGroupNotFound
        case 1: return await body(matches[0].id)
        default: return ambiguousName(ids: matches.map(\.id))
        }
    }
}
