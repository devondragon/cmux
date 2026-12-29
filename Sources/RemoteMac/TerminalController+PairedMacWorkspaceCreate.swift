import CmuxControlSocket
import Foundation

/// Fork: a paired Mac can make a workspace in one of this Mac's groups.
extension TerminalController {
    /// Makes a workspace in one of this Mac's groups, as `workspace.group.new_workspace` does.
    ///
    /// - Parameter params: The parameters of `workspace.create`, with a `group_id`.
    /// - Returns: The same answer as `workspace.create`, or an error. Nothing is made then.
    func createWorkspaceForPairedMac(params: [String: Any]) -> V2CallResult {
        .err(code: "unavailable", message: "Not implemented", data: nil)
    }
}
