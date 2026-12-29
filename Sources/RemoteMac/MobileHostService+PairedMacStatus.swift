import CmuxCloud
import CmuxRemoteMac
import Foundation

/// Fork: what `mobile.host.status` tells a paired Mac.
extension MobileHostService {
    /// The capabilities whose requests and events `RemoteMacRequestRules` lets a paired Mac use.
    private nonisolated static let pairedMacCapabilities: Set<String> = [
        "events.v1",
        "notification.feed.v1",
        "terminal.bytes.v1",
        "terminal.replay.v1",
        terminalInputOrderedCapability,
        "terminal.viewport.v1",
        terminalSharedSizingCapability,
        "workspace.close.v1"
    ]

    /// The host's identity and what mirroring can use.
    ///
    /// The status for this Mac's account also has push settings, routes and compatible tags, which
    /// a paired Mac doesn't need, and says that the caller is on the same account, which nobody checked.
    ///
    /// - Parameter deviceID: The ID of this Mac's key. The laptop knows it from pairing and checks it on every connection.
    nonisolated static func pairedMacStatusResult(deviceID: String?) -> MobileHostRPCResult {
        guard let deviceID, !deviceID.isEmpty else {
            return .failure(MobileHostRPCError(code: "unavailable", message: "The Mac identity is not available."))
        }
        var payload: [String: Any] = [
            "mac_device_id": deviceID,
            // As in the profile that the laptop saved, because it compares the two.
            "mac_instance_tag": RemoteMacProfile(name: "", instanceTag: MobileHostIdentity.instanceTag()).instanceTag,
            "terminal_theme_revision_epoch": terminalThemeRevisionEpoch,
            "capabilities": mobileHostCapabilities.filter(pairedMacCapabilities.contains)
        ]
        if let name = MobileHostIdentity.instanceDisplayName() { payload["mac_display_name"] = name }
        return .ok(payload)
    }
}
