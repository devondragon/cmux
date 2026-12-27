#if DEBUG
import CmuxTerminal
import Foundation

/// Fork: times single keystrokes from this Mac to the host's shell and back,
/// which is the delay a person feels before a character appears.
@MainActor
struct RemoteMacTypingDelay {
    struct Summary: Equatable, Sendable {
        let count: Int
        let medianMilliseconds: Double
        let p95Milliseconds: Double
        let maximumMilliseconds: Double

        init?(milliseconds samples: [Double]) {
            guard !samples.isEmpty else { return nil }
            let sorted = samples.sorted()
            count = sorted.count
            medianMilliseconds = sorted[(sorted.count - 1) / 2]
            p95Milliseconds = sorted[Int((Double(sorted.count) * 0.95).rounded(.up)) - 1]
            maximumMilliseconds = sorted[sorted.count - 1]
        }

        var payload: [String: Any] {
            ["count": count, "median_ms": medianMilliseconds, "p95_ms": p95Milliseconds, "max_ms": maximumMilliseconds]
        }
    }

    let session: DeviceTerminalMirrorSession
    let link: DeviceLink
    var clock = ContinuousClock()

    /// Request and reply only, without a terminal: the network's share of the delay.
    func roundTrips(count: Int) async throws -> Summary? {
        var samples: [Double] = []
        for _ in 0 ..< count {
            let start = clock.now
            _ = try await link.request("mobile.host.status")
            samples.append(Self.milliseconds(start.duration(to: clock.now)))
        }
        return Summary(milliseconds: samples)
    }

    /// Types `x` at the prompt `count` times, waits for each echo, then erases them.
    /// Run it at an idle shell prompt: other output would be counted as an echo.
    func keystrokes(count: Int) async throws -> Summary? {
        var samples: [Double] = []
        for _ in 0 ..< count {
            // A new stream per key, so late output from the previous key is not counted.
            let echoes = link.terminalEvents.stream(surfaceID: session.remoteSurfaceID)
            let start = clock.now
            session.inputRouter.enqueue(.bytes(Data("x".utf8)))
            guard await Self.firstBytes(in: echoes) else { throw DeviceLinkError.notConnected }
            samples.append(Self.milliseconds(start.duration(to: clock.now)))
            // Spaces keys like fast typing, so each one is its own request.
            try await clock.sleep(for: .milliseconds(80))
        }
        session.inputRouter.enqueue(.bytes(Data(repeating: 0x7F, count: count)))
        return Summary(milliseconds: samples)
    }

    private static func firstBytes(in events: AsyncStream<DeviceTerminalEvent>) async -> Bool {
        for await event in events {
            switch event {
            case .bytes: return true
            case .linkLost: return false
            default: continue
            }
        }
        return false
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
    }
}
#endif
