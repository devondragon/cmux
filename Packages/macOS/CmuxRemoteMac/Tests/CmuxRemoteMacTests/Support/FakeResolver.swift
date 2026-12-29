import CmuxRemoteMac
import Foundation
import Network

/// A name service with prepared answers, one for each lookup. The last one repeats.
actor FakeResolver: RemoteMacResolving {
    private var answers: [[NWEndpoint.Host]]
    private(set) var names: [String] = []

    init(_ answers: [NWEndpoint.Host]...) {
        self.answers = answers
    }

    func addresses(for host: String) throws -> [NWEndpoint.Host] {
        names.append(host)
        guard let next = answers.first else { throw URLError(.cannotFindHost) }
        if answers.count > 1 { answers.removeFirst() }
        return next
    }
}
