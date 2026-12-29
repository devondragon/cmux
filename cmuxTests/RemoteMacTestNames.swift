import Observation

/// Finds names only when told to, like a name server that is slow or gone.
@MainActor
@Observable
final class RemoteMacTestNames {
    /// The address of each lookup, in order.
    private(set) var asked: [String] = []
    @ObservationIgnored private var waiting: [Int: CheckedContinuation<String?, Never>] = [:]

    func find(_ address: String) async -> String? {
        await withCheckedContinuation { continuation in
            waiting[asked.count] = continuation
            asked.append(address)
        }
    }

    /// Ends one lookup. Its number is its place in ``asked``.
    func answer(_ lookup: Int, with name: String?) {
        waiting.removeValue(forKey: lookup)?.resume(returning: name)
    }

    /// Ends the lookups that are left.
    func finish() {
        for lookup in waiting.keys { answer(lookup, with: nil) }
    }
}
