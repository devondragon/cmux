import Foundation

/// One search of a ``RemoteMacFinder``, and what it knows.
actor RemoteMacSearch {
    /// Who answered at an address.
    private enum Answer {
        case host(RemoteMacID)
        case thisMac
    }

    /// Until the next look at Tailscale's list, and at the candidates that didn't answer.
    private static let interval: Duration = .seconds(10)

    /// How many addresses from the local network one search asks at all. A device there could otherwise
    /// keep this Mac busy by announcing new ones.
    private static let maximumLocalAddresses = 30

    private let identify: @Sendable (RemoteMacAddress) async throws -> RemoteMacID
    private let report: @Sendable (RemoteMacFindings) -> Void
    private var findings = RemoteMacFindings()
    /// What the local network announces now.
    private var announced: [RemoteMacCandidate] = []
    private var answers: [RemoteMacAddress: Answer] = [:]
    private var asking: Set<RemoteMacAddress> = []
    private var localAddresses: Set<RemoteMacAddress> = []

    init(
        identify: @escaping @Sendable (RemoteMacAddress) async throws -> RemoteMacID,
        report: @escaping @Sendable (RemoteMacFindings) -> Void
    ) {
        self.identify = identify
        self.report = report
    }

    /// Searches until the task is canceled.
    func run(
        local: any RemoteMacLocalSearching, tailscaleStatus: @escaping @Sendable () async -> Data?,
        clock: any Clock<Duration>
    ) async {
        let (candidates, candidate) = AsyncStream<RemoteMacCandidate>.makeStream()
        await withDiscardingTaskGroup { group in
            group.addTask {
                for await event in local.events() {
                    for next in await self.handle(event) { candidate.yield(next) }
                }
            }
            group.addTask {
                repeat {
                    for next in await self.announced { candidate.yield(next) }
                    // Without Tailscale this is over at once, and the local network goes on.
                    if let status = await tailscaleStatus() {
                        for next in RemoteMacTailscalePeers(statusJSON: status).candidates { candidate.yield(next) }
                    }
                } while (try? await clock.sleep(for: Self.interval)) != nil
            }
            for await candidate in candidates where startAsking(candidate) {
                group.addTask { await self.ask(candidate) }
            }
        }
    }

    /// - Returns: The candidates to ask.
    private func handle(_ event: RemoteMacLocalSearchEvent) -> [RemoteMacCandidate] {
        switch event {
        case .candidates(let candidates):
            announced = Array(candidates.prefix(RemoteMacFindings.maximumLocalHosts))
            update { _ in }
            return announced
        case .isDenied(let isDenied):
            update { $0.isLocalNetworkDenied = isDenied }
            return []
        }
    }

    /// Takes a candidate's turn, unless it has one or has answered already.
    private func startAsking(_ candidate: RemoteMacCandidate) -> Bool {
        guard answers[candidate.address] == nil else { return false }
        if candidate.source == .localNetwork, !localAddresses.contains(candidate.address) {
            guard localAddresses.count < Self.maximumLocalAddresses else { return false }
            localAddresses.insert(candidate.address)
        }
        return asking.insert(candidate.address).inserted
    }

    private func ask(_ candidate: RemoteMacCandidate) async {
        defer { asking.remove(candidate.address) }
        do {
            let id = try await identify(candidate.address)
            answers[candidate.address] = .host(id)
            update { $0.add(id, from: candidate) }
        } catch RemoteMacConnectionError.thisMac {
            answers[candidate.address] = .thisMac
        } catch {
            // Most Macs don't run dmux. The next look asks again.
        }
    }

    private func update(_ change: (inout RemoteMacFindings) -> Void) {
        var new = findings
        change(&new)
        new.showCodes(of: Set(announced.compactMap {
            if case .host(let id)? = answers[$0.address] { id } else { nil }
        }))
        guard new != findings else { return }
        findings = new
        report(new)
    }
}
