public import Foundation

/// App-bundle-resolved messages returned by non-interactive window close.
public struct ControlWindowCloseStrings: Sendable, Equatable {
    public let confirmationRequired: String
    /// Fork: for a window whose saved groups have workspaces that cannot be saved.
    public let confirmationRequiredForSavedGroups: String

    public init(
        confirmationRequired: String,
        confirmationRequiredForSavedGroups: String = "One or more workspaces or Dock surfaces have a running process or can't be saved with their group; retry with --force"
    ) {
        self.confirmationRequired = confirmationRequired
        self.confirmationRequiredForSavedGroups = confirmationRequiredForSavedGroups
    }
}

public extension ControlWindowContext {
    func controlWindowCloseStrings() -> ControlWindowCloseStrings {
        ControlWindowCloseStrings(
            confirmationRequired: "One or more workspaces or Dock surfaces have a running process; retry with --force"
        )
    }

    func controlCloseWindow(id: UUID, force: Bool) -> ControlWindowCloseResolution {
        controlCloseWindow(id: id)
            ? .resolved
            : .notFound
    }
}
