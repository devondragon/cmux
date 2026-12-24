import Foundation

extension Workspace {
    /// Keeps sleeping agents asleep until this workspace is first shown.
    ///
    /// Restoring a workspace selects and focuses tabs, during the restore and
    /// shortly after it, and both normally wake a sleeping agent. While the
    /// hold is on, only an explicit request wakes one: the Resume button,
    /// `cmux agent wake`, a remote viewer attaching, or input that is typed or
    /// sent through the socket or AppleScript.
    /// `setAgentHibernationAutoResumePresentationVisible(true)` ends the hold.
    func holdAgentsAsleepUntilShown() {
        holdsAgentsAsleep = true
        setAgentHibernationAutoResumePresentationVisible(false)
    }

    /// Whether ending the hold has to move focus. Focus requests for a sleeping
    /// terminal were dropped during the hold. Anything else that has focus
    /// already got it, and focusing it again could take the keyboard from a
    /// sidebar text field or the command palette.
    var focusedTerminalIsAsleep: Bool {
        focusedPanelId.flatMap { terminalPanel(for: $0) }?.isAgentHibernated == true
    }
}
