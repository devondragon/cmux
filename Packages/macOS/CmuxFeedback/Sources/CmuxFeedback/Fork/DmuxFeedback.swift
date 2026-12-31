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
        guard DmuxIdentity.matches(appBundleIdentifier) else { return false }
        open(DmuxLinks.issues)
        return true
    }

    /// The answer to a script that submits feedback to dmux, or nil in cmux.
    static func notSentMessage(appBundleIdentifier: String? = Bundle.main.bundleIdentifier) -> String? {
        guard DmuxIdentity.matches(appBundleIdentifier) else { return nil }
        return String(format: String(
            localized: "feedback.dmux.notSent",
            defaultValue: "dmux doesn't send feedback. Open an issue at %@ instead.",
            bundle: .module
        ), DmuxLinks.issues.absoluteString)
    }
}
