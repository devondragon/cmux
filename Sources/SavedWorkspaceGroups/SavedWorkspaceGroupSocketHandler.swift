import CmuxControlSocket
import CmuxWorkspaces
import Foundation

/// Runs saved workspace group requests from the control socket and describes the outcome as JSON.
@MainActor
struct SavedWorkspaceGroupSocketHandler {
    let controller: SavedWorkspaceGroupController

    func run(_ command: SavedWorkspaceGroupSocketCommand) async -> ControlCallResult {
        switch command {
        case .close(let groupId, let manager, let force, let callerPanelId):
            await close(groupId, in: manager, force: force, callerPanelId: callerPanelId)
        case .list:
            await list()
        case .open(let savedGroup, let destination, let activate):
            await open(savedGroup, destination: destination, activate: activate)
        case .delete(let savedGroup):
            await delete(savedGroup)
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
            let groups = try await controller.listings().map { listing -> JSONValue in
                .object([
                    "id": .string(listing.id.uuidString),
                    "name": listing.name.map(JSONValue.string) ?? .null,
                    "workspace_count": listing.workspaceCount.map { .int(Int64($0)) } ?? .null,
                    // An unreadable file without a modification date has no date to report.
                    "saved_at": listing.savedAt == .distantPast
                        ? .null : .string(listing.savedAt.ISO8601Format()),
                    "readable": .bool(listing.isReadable),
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
        await withSavedGroup(savedGroup) { listing in
            let id = listing.id
            do {
                let result = try await controller.open(ids: [id], destination: destination, activate: activate)
                let opened = result.openedGroupIds.contains(id)
                return .ok(.object([
                    "group_id": .string(id.uuidString),
                    "opened": .bool(opened),
                    // A group that did not open keeps its whole copy. One that did can keep it too.
                    "still_saved": .bool(!opened || result.keptGroupIds.contains(id)),
                    // Nothing failed, so every workspace was open already, without its group.
                    "open_outside_group": .bool(
                        !opened && result.missingWorkspaceTitles.isEmpty && (listing.workspaceCount ?? 0) > 0
                    ),
                    "missing_workspaces": .array(result.missingWorkspaceTitles.map(JSONValue.string)),
                ]))
            } catch {
                return openFailure(error)
            }
        }
    }

    private func delete(_ savedGroup: String) async -> ControlCallResult {
        await withSavedGroup(savedGroup) { listing in
            do {
                try await controller.delete(id: listing.id)
                return .ok(.object(["group_id": .string(listing.id.uuidString)]))
            } catch {
                return deleteFailure(error)
            }
        }
    }

    /// Runs `body` with the group that `savedGroup` names: an ID, or a whole name in any case.
    private func withSavedGroup(
        _ savedGroup: String, _ body: (SavedWorkspaceGroupListing) async -> ControlCallResult
    ) async -> ControlCallResult {
        let listings: [SavedWorkspaceGroupListing]
        do {
            listings = try await controller.listings()
        } catch {
            return listFailure(error)
        }
        if let id = UUID(uuidString: savedGroup), let listing = listings.first(where: { $0.id == id }) {
            return await body(listing)
        }
        let matches = listings.filter { $0.name?.compare(savedGroup, options: .caseInsensitive) == .orderedSame }
        switch matches.count {
        case 0: return savedGroupNotFound
        case 1: return await body(matches[0])
        default: return ambiguousName(ids: matches.map(\.id))
        }
    }
}
