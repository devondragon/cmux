#if DEBUG
import Foundation

extension TerminalController {
    /// Fork: `debug.remote_mac {action: status | open | measure, workspace_id?, focus?, panel_id?, count?}`.
    nonisolated func socketWorkerRemoteMacPrototypeResponse(id: Any?, params: [String: Any]) -> String {
        let action = params["action"] as? String ?? "status"
        let workspaceID = params["workspace_id"] as? String
        let panelID = (params["panel_id"] as? String).flatMap(UUID.init(uuidString:))
        let focus = params["focus"] as? Bool ?? false
        let count = min(max((params["count"] as? NSNumber)?.intValue ?? 50, 1), 200)
        return v2AsyncResultCall(id: id, timeoutSeconds: 60) { @MainActor in
            guard let prototype = AppDelegate.shared?.remoteMacPrototype else {
                return .err(code: "unavailable", message: "The remote Mac prototype is not running", data: nil)
            }
            do {
                switch action {
                case "status":
                    return .ok(prototype.status)
                case "open":
                    guard let workspaceID else {
                        return .err(code: "invalid_params", message: "open requires workspace_id", data: nil)
                    }
                    return .ok(try await prototype.openWorkspace(id: workspaceID, focus: focus))
                case "measure":
                    return .ok(try await prototype.measureTypingDelay(panelID: panelID, count: count))
                default:
                    return .err(code: "invalid_params", message: "Unknown action \(action)", data: nil)
                }
            } catch {
                return .err(code: "failed", message: error.localizedDescription, data: nil)
            }
        }
    }
}
#endif
