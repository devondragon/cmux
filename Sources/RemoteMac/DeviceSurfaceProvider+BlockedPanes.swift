import Foundation

/// Fork: panes that say why their Mac won't reconnect.
extension DeviceSurfaceProvider {
    /// Shows the reason in every mirrored pane while the link has given up, and removes it afterward.
    func showWhyTheLinkGaveUp() {
        let reason: String? = if case .blocked(let failure) = link.phase { failure.message } else { nil }
        for session in sessions.values { session.attachment.setBlockedReason(reason) }
    }
}
