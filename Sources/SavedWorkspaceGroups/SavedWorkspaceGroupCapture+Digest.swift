import CmuxWorkspaces
import CryptoKit
import Foundation

extension SavedWorkspaceGroupCapture {
    /// A digest of everything that decides what ``merged(into:)`` returns,
    /// except the date.
    ///
    /// Two captures with the same digest do the same to the same copy. The
    /// reverse is not certain, because some values are encoded in no fixed
    /// order. That costs one needless comparison.
    ///
    /// - Returns: `nil` if the capture cannot be encoded.
    func digest() -> Data? {
        var contents = self
        contents.capturedAt = .distantPast
        // Sets are encoded in no fixed order, so their values are added sorted.
        contents.departedStableIds = []
        contents.tabsNotRunning = []
        let encoded = try? SessionSnapshotCodingStack().run {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try encoder.encode(contents)
        }
        guard let encoded else { return nil }
        var hash = SHA256()
        hash.update(data: encoded)
        let departed = departedStableIds.map { "departed \($0)" }
        let notRunning = tabsNotRunning.map { "not running \($0.workspaceStableId) \($0.isInDock) \($0.panelId)" }
        for line in departed.sorted() + notRunning.sorted() {
            hash.update(data: Data(line.utf8))
        }
        return Data(hash.finalize())
    }
}
