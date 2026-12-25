public import Foundation

/// The result of a non-interactive window close request.
public enum ControlWindowCloseResolution: Sendable, Equatable {
    case resolved
    case confirmationRequired(workspaceIDs: [UUID])
    /// Fork: at least one of these workspaces is in a saved group and cannot be
    /// saved with it. The others can have a running process.
    case confirmationRequiredForSavedGroups(workspaceIDs: [UUID])
    case notFound
}
