import CmuxSurfaceCatalogModel
import Foundation

/// An error of the code that SSH hosts and Cloud machines share.
public protocol DmuxMachineError: LocalizedError {
    /// Whether the text is about cmux Cloud, so that it makes no sense for an SSH host.
    var isAboutCloud: Bool { get }
}

/// What `cmux ssh` says when it can't open a workspace. It shares its socket wrapper
/// with cmux Cloud, whose fallback sentence would send the reader to `cmux vm ls`.
public enum DmuxSSHOpenErrorText {
    /// The sentence for `error`, or nil if the wrapper already reports the error's own text.
    public static func text(for error: Error) -> String? {
        if error is SurfaceCatalogError || error is SurfaceTransferRejection { return nil }
        switch error as? CloudMachineLink.LinkError {
        case .clientMissing:
            return String(
                localized: "dmux.ssh.open.clientMissing",
                defaultValue: "This app was built without cmux-tui, the program that connects SSH workspaces. Install the latest release."
            )
        case .requestTimedOut:
            // Its own text is about a Cloud machine.
            break
        case .some:
            return CloudMachineLink.errorText(error)
        case nil:
            if error is SSHTuiPreflightError { return CloudMachineLink.errorText(error) }
        }
        let failure = CloudDiagnosticFailure.classify(error)
        return String(
            format: String(localized: "dmux.ssh.open.failed", defaultValue: "The SSH workspace couldn't be opened: %@"),
            failure == .unknown ? CloudMachineLink.errorText(error) : failure.rawValue
        )
    }

    /// The app gave up on the open after `seconds`.
    public static func timedOut(seconds: Int) -> String {
        String(
            format: String(localized: "dmux.ssh.open.timedOut", defaultValue: "The SSH workspace didn't open within %@ seconds."),
            String(seconds)
        )
    }
}
