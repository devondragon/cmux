/// Fork: how `RemoteMacNotices` shows an alert.
@MainActor
protocol RemoteMacAlerting {
    /// Waits until an alert can appear without covering or blocking another dialog. Ends early when
    /// the task is canceled.
    func waitUntilPossible() async

    /// Shows an alert. Canceling the task closes it.
    ///
    /// - Returns: Whether the user dismissed it.
    func show(_ text: String) async -> Bool
}
