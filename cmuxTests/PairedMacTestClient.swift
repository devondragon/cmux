import CMUXMobileCore
import Foundation

/// The laptop's side of a connection that the host has let in: sends requests and reads what comes back.
@MainActor
final class PairedMacTestClient {
    struct Reply {
        /// Nil when the request worked.
        let errorCode: String?
        let result: [String: Any]
    }

    /// The host closed the connection.
    struct Ended: Error {}

    private let transport: any CmxByteTransport
    private var buffer = Data()
    /// Messages that arrived while waiting for another one.
    private var messages: [[String: Any]] = []
    private var lastID = 0
    /// Set when something took more than 10 seconds. The connection is closed then.
    private var isLate = false

    init(_ transport: any CmxByteTransport) {
        self.transport = transport
    }

    /// Sends a request and waits for its reply.
    ///
    /// - Parameter auth: The account credentials to send along, as an iPhone does.
    func request(
        _ method: String, _ params: [String: Any] = [:], auth: [String: String]? = nil
    ) async throws -> Reply {
        lastID += 1
        let id = String(lastID)
        var request: [String: Any] = ["id": id, "method": method, "params": params]
        request["auth"] = auth
        let body = try JSONSerialization.data(withJSONObject: request)
        try await transport.send(try MobileSyncFrameCodec.encodeFrame(body))
        let reply = try await next { $0["id"] as? String == id }
        return Reply(
            errorCode: (reply["error"] as? [String: Any])?["code"] as? String,
            result: reply["result"] as? [String: Any] ?? [:]
        )
    }

    /// Asks for something harmless that every paired Mac may ask for.
    func isAnswered() async -> Bool {
        guard let reply = try? await request("mobile.events.probe", ["stream_id": "probe"]) else { return false }
        return reply.errorCode == nil
    }

    func subscribe(to topic: String) async throws -> Reply {
        try await request("mobile.events.subscribe", ["stream_id": "events", "topics": [topic]])
    }

    /// Waits for an event that the test sent. The app can send its own, so each has a mark.
    func waitForEvent(marked mark: String) async throws {
        _ = try await next { Self.isEvent($0, marked: mark) }
    }

    /// Whether an event has arrived that nobody waited for.
    func hasEvent(marked mark: String) -> Bool {
        messages.contains { Self.isEvent($0, marked: mark) }
    }

    private static func isEvent(_ message: [String: Any], marked mark: String) -> Bool {
        (message["payload"] as? [String: Any])?["mark"] as? String == mark
    }

    /// Waits until the host closes the connection.
    ///
    /// - Returns: How many messages arrived before that and that nobody asked for, or nil when
    ///   the host kept the connection open.
    func messagesUntilEnd() async -> Int? {
        _ = try? await next { _ in false }
        return isLate ? nil : messages.count
    }

    func close() async {
        await transport.close()
    }

    private func next(where matches: ([String: Any]) -> Bool) async throws -> [String: Any] {
        let deadline = Task {
            try await Task.sleep(for: .seconds(10))
            isLate = true
            await transport.close()
        }
        defer { deadline.cancel() }
        while true {
            if let index = messages.firstIndex(where: matches) { return messages.remove(at: index) }
            guard let bytes = try await transport.receive() else { throw Ended() }
            buffer.append(bytes)
            for frame in try MobileSyncFrameCodec.decodeFrames(from: &buffer) {
                messages.append(try JSONSerialization.jsonObject(with: frame) as? [String: Any] ?? [:])
            }
        }
    }
}
