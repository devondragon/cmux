/// What made the session capture that saved groups are written from.
enum SavedWorkspaceGroupCaptureSource {
    /// The autosave, while the group stays open. It has no scrollback.
    case automatic
    /// Quitting the app, which closes every window. It has scrollback.
    ///
    /// Only the normal quit and the power-off observer use it, because they wait
    /// for the writes. Other saves while the app ends cannot wait, so they pass
    /// no source, and the copies stay as the last automatic save left them.
    case quit
}
