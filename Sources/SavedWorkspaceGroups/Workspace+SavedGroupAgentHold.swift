import Foundation

extension Workspace {
    /// Keeps sleeping agents asleep until this workspace is first shown.
    ///
    /// Restoring a workspace selects and focuses tabs, during the restore and
    /// shortly after it, and both normally wake a sleeping agent. While the
    /// hold is on, only an explicit request wakes one: the Resume button,
    /// `cmux agent wake`, typed input or a remote viewer attaching.
    /// `setAgentHibernationAutoResumePresentationVisible(true)` ends the hold.
    func holdAgentsAsleepUntilShown() {
        holdsAgentsAsleep = true
        setAgentHibernationAutoResumePresentationVisible(false)
    }
}
