import Foundation

/// Tells one version of a saved group's file from a later one with the same id.
///
/// Every save writes a new file, so saving the group again changes this.
public struct SavedWorkspaceGroupRevision: Sendable, Equatable {
    private let fileNumber: UInt64?
    private let modified: Date?
    private let size: UInt64?

    init(attributes: [FileAttributeKey: Any]) {
        fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        modified = attributes[.modificationDate] as? Date
        size = (attributes[.size] as? NSNumber)?.uint64Value
    }
}
