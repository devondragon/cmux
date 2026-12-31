import CmuxSurfaceCatalogModel
import Foundation

/// What `cmux ssh` says when it can't open a workspace. It shares its socket wrapper
/// with cmux Cloud, whose fallback sentence would send the reader to `cmux vm ls`.
public enum DmuxSSHOpenErrorText {
    /// The sentence for `error`, or nil if the wrapper already reports the error's own text.
    public static func text(for error: Error) -> String? {
        if error is SurfaceCatalogError || error is SurfaceTransferRejection { return nil }
        if error is SSHTuiPreflightError || error is CloudMachineLink.LinkError, !isClientMissing(error) {
            return CloudMachineLink.errorText(error)
        }
        return String(
            localized: "socket.cloudVM.requestFailed",
            defaultValue: "The Cloud VM request failed. Retry, or check the machine's status with `cmux vm ls`."
        )
    }

    /// The app gave up on the open after `seconds`.
    public static func timedOut(seconds: Int) -> String {
        "VM request timed out after \(seconds) seconds"
    }

    private static func isClientMissing(_ error: Error) -> Bool {
        if case .clientMissing? = error as? CloudMachineLink.LinkError { return true }
        return false
    }
}
