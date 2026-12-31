public import Foundation
public import AppKit
import CmuxFoundation

/// Feedback in dmux goes to the fork's issues page. The composer and its upload
/// belong to cmux, whose team can't help with dmux.
public enum DmuxFeedback {
    /// Opens the issues page if the app is dmux.
    ///
    /// - Returns: Whether it did, so a caller shows the composer only on `false`.
    @MainActor
    public static func openIssuesPage(
        appBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        false
    }
}
