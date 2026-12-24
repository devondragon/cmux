/// What made the session capture that saved groups are written from.
enum SavedWorkspaceGroupCaptureSource {
    /// The autosave, while the group stays open. It has no scrollback.
    case automatic
    /// Quitting the app, which closes every window. It has scrollback.
    case quit
}
