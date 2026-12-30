extension AppDelegate {
    /// Fork: see ``SavedWorkspaceGroupHosting``. Without the list of paired Macs, nothing follows them.
    func inTurn<Value: Sendable>(
        ofHosts hostIDs: Set<String>, _ work: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        guard let pairedMacs = SurfaceCatalog.shared.pairedMacs else { return try await work() }
        return try await pairedMacs.inTurn(ofHosts: hostIDs, work)
    }
}
