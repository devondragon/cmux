import CMUXMobileCore
import Foundation

/// The host's end of a connection, which writes down the requests and answers that pass through.
actor RemoteMacRecordingTransport: CmxByteTransport {
    private let transport: any CmxByteTransport
    private let requests: RemoteMacTestRequests
    private var incoming = Data()
    private var outgoing = Data()

    init(_ transport: any CmxByteTransport, requests: RemoteMacTestRequests) {
        self.transport = transport
        self.requests = requests
    }

    func connect() async throws {
        try await transport.connect()
    }

    func receive() async throws -> Data? {
        guard let bytes = try await transport.receive() else { return nil }
        incoming.append(bytes)
        for message in try messages(in: &incoming) {
            await requests.add(RemoteMacTestRequests.Request(
                id: message["id"] as? String ?? "", method: message["method"] as? String ?? "",
                hasAuth: message["auth"] != nil
            ))
        }
        return bytes
    }

    func send(_ data: Data) async throws {
        outgoing.append(data)
        for message in try messages(in: &outgoing) {
            // Events have no ID.
            guard let id = message["id"] as? String else { continue }
            await requests.answer(id, errorCode: (message["error"] as? [String: Any])?["code"] as? String)
        }
        try await transport.send(data)
    }

    func close() async {
        await transport.close()
    }

    private func messages(in buffer: inout Data) throws -> [[String: Any]] {
        try MobileSyncFrameCodec.decodeFrames(from: &buffer).compactMap {
            try JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
    }
}
