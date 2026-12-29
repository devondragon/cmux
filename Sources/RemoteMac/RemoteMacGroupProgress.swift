import CmuxRemoteMac
import Foundation

/// Fork: the host's group that is being opened, and how far that is.
struct RemoteMacGroupProgress: Equatable {
    /// As the host sent it. Two hosts can have a group with the same one.
    let id: String
    let host: RemoteMacID
    /// How many of the workspaces that have to open are done, also when one failed.
    var done = 0
    /// How many workspaces have to open, or 0 until that is known.
    var total = 0

    /// For example "2 of 5", or nil until there is something to count.
    var text: String? {
        guard total > 0 else { return nil }
        return String(localized: "remoteMac.connect.openGroup.progress", defaultValue: "\(done) of \(total)")
    }
}
