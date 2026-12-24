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
        // A set is encoded in no fixed order, so its ids are added sorted.
        contents.departedStableIds = []
        let encoded = try? SessionSnapshotCodingStack().run {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try encoder.encode(contents)
        }
        guard let encoded else { return nil }
        var hash = SHA256()
        hash.update(data: encoded)
        for id in departedStableIds.map(\.uuidString).sorted() {
            hash.update(data: Data(id.utf8))
        }
        return Data(hash.finalize())
    }
}
