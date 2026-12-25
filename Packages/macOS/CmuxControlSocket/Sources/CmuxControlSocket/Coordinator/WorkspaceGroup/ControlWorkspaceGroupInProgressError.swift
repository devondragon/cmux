/// Fork: a workspace group cannot be deleted now, because another action is
/// saving, opening, closing or deleting it.
public struct ControlWorkspaceGroupInProgressError: Error, Sendable, Equatable {
    /// The localized message for the client, resolved against the app bundle.
    public let message: String

    /// Creates the error.
    ///
    /// - Parameter message: The localized message for the client.
    public init(message: String) {
        self.message = message
    }
}
