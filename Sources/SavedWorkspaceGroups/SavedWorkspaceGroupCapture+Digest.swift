import CryptoKit
import Foundation

extension SavedWorkspaceGroupCapture {
    /// A digest of everything that decides whether ``merged(into:)`` finds a
    /// change, for a capture that is not ``isAlwaysWritten``.
    ///
    /// Two captures with the same digest are both a change to a copy, or both
    /// not. What the comparison ignores, such as titles, output and the
    /// selected workspace, is not in it, so a busy group does not get a new
    /// digest all the time.
    ///
    /// - Returns: `nil` if the capture cannot be encoded.
    func digest() -> Data? {
        // The same function that compares the merged copy with the earlier one.
        let contents = SessionTabManagerSnapshot(
            selectedWorkspaceIndex: nil, workspaces: workspaces, workspaceGroups: [group]
        )
        guard let compared = try? contents.savedGroupContents() else { return nil }
        // The rest decides what the merge takes from the earlier copy, and which
        // workspace is the header. Sets have no fixed order, so they are sorted.
        let header = [
            "header \(String(describing: headerStableId)) \(String(describing: group.anchorWorkspaceId))",
            "fresh agents \(hasFreshAgents)",
            "past the tab limit \(exceedsTabLimit)",
        ]
        let departed = departedStableIds.map { "departed \($0)" }
        let notRunning = tabsNotRunning.map { "not running \($0.workspaceStableId) \($0.isInDock) \($0.panelId)" }
        var hash = SHA256()
        hash.update(data: compared)
        for line in header + departed.sorted() + notRunning.sorted() {
            hash.update(data: Data("\n\(line)".utf8))
        }
        return Data(hash.finalize())
    }
}
