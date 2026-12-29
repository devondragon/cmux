import Foundation
import Observation

/// The requests that a test host got from its laptops, in order, with how each was answered.
@MainActor
@Observable
final class RemoteMacTestRequests {
    struct Request: Sendable {
        let id: String
        let method: String
        /// Whether the message had an `auth` field, whatever was in it.
        let hasAuth: Bool
        /// Set when the host refused.
        var errorCode: String?
        var isAnswered = false
    }

    private(set) var all: [Request] = []

    var methods: Set<String> { Set(all.map(\.method)) }

    /// How often a method was asked for and answered without an error.
    func successes(of method: String) -> Int {
        all.count { $0.method == method && $0.isAnswered && $0.errorCode == nil }
    }

    func add(_ request: Request) {
        all.append(request)
    }

    func answer(_ id: String, errorCode: String?) {
        guard let index = all.lastIndex(where: { $0.id == id }) else { return }
        all[index].errorCode = errorCode
        all[index].isAnswered = true
    }
}
