import CmuxWorkspaces
import Foundation

/// The last capture that was compared with a group's copy, and how that ended.
///
/// While the same capture comes again and the file is still the same version,
/// the result would be the same, so the copy does not have to be read.
struct SavedWorkspaceGroupAppliedCapture: Sendable {
    /// From ``SavedWorkspaceGroupCapture/digest()``.
    let digest: Data
    /// The version of the file, or `nil` if there was none. Any other write to
    /// the file changes it.
    let revision: SavedWorkspaceGroupRevision?
    /// Why the capture cannot be saved over this version of the file: it is past
    /// a limit, or this build cannot decode the file. `nil` if the copy now has
    /// what was captured.
    let failure: SavedWorkspaceGroupError?
}
