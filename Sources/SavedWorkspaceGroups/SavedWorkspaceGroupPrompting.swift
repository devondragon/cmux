import AppKit

/// The questions and messages that closing, opening and deleting saved groups can show.
@MainActor
protocol SavedWorkspaceGroupPrompting {
    /// Asks whether to close a group although that stops or loses something.
    func confirmClose(_ review: SavedWorkspaceGroupCloseReview, in window: NSWindow?) async -> Bool
    /// Asks whether to delete saved groups for good.
    func confirmDelete(_ rows: [SavedWorkspaceGroupPickerRow], in window: NSWindow?) async -> Bool
    /// Shows a message and waits until it is dismissed.
    func show(_ message: SavedWorkspaceGroupMessage, in window: NSWindow?) async
}
