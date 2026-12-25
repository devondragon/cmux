import Foundation

/// One open group as it was captured, and what a save needs to know about the capture.
///
/// It holds only values, so merging and comparing can run off the main thread.
///
/// A new value that ``merged(into:)`` uses must also go into ``digest()``.
struct SavedWorkspaceGroupCapture: Sendable {
    /// The group's details. Its `anchorMemberIndex` can count workspaces that
    /// are not in `workspaces`, so it does not find the header.
    var group: SessionWorkspaceGroupSnapshot
    /// The open header, also if it cannot be saved. `nil` for a group without workspaces.
    var headerStableId: UUID?
    /// Open workspaces that can be saved, in sidebar order.
    var workspaces: [SessionWorkspaceSnapshot]
    /// Stable ids seen in this group since launch that are not in it now.
    var departedStableIds: Set<UUID>
    /// The window without workspaces and Dock.
    var shell: SessionWindowSnapshot
    /// The workspace selected in the window. It can be one outside the group.
    var selectedStableId: UUID?
    /// Whether the window closes with the group. The copy then records its frame.
    var closesWindow: Bool
    /// Whether the capture includes what the terminals show. Some terminals can
    /// still lack their text.
    var hasScrollback: Bool
    /// Whether running agents were searched for just before the capture.
    var hasFreshAgents: Bool
    /// The tabs whose terminal is not running. A restored tab starts when its
    /// turn comes or when it is shown, so until then, finding no agent or other
    /// command in it does not mean that one ended.
    var tabsNotRunning: Set<SavedWorkspaceGroupTab>
    /// Save Group on a group that ignores its copy: nothing of the copy is kept.
    /// If nothing was captured, a copy that has workspaces stays as it is.
    var replacesCopy: Bool
    /// Whether a workspace, or its Dock, has more tabs than a snapshot holds.
    var exceedsTabLimit: Bool
    /// When the capture was made, which becomes the copy's date.
    var capturedAt: Date

    /// Whether to write the copy even if nothing changed that the comparison sees.
    /// The comparison leaves out scrollback, so without this, new scrollback would be lost.
    var isAlwaysWritten: Bool { closesWindow || hasScrollback || replacesCopy }
}
