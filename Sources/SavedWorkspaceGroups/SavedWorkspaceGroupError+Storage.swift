import CmuxWorkspaces

extension SavedWorkspaceGroupError {
    /// Runs `operation` and rethrows store errors as ``storage(_:)``.
    @MainActor
    static func wrappingStoreErrors<Value: Sendable>(
        _ operation: () async throws -> Value
    ) async throws -> Value {
        do {
            return try await operation()
        } catch let error as SavedWorkspaceGroupStoreError {
            throw SavedWorkspaceGroupError.storage(error)
        }
    }
}
