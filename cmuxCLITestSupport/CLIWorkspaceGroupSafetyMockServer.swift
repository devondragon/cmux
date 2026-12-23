import Darwin
import Foundation

/// One-request control-socket fixture for workspace-group CLI commands.
struct CLIWorkspaceGroupSafetyMockServer: Sendable {
    private let socketPath: String
    private let listenerDescriptor: Int32
    /// Fork: a JSON object with the reply's `ok` and `result` or `error`, instead of the built-in ones.
    /// An empty string never replies and waits for the CLI to give up.
    private let replyJSON: String?
    /// Fork: the reply to a `debug.terminals` lookup, in the same form. The
    /// lookup is not returned, and an empty string never answers it.
    private let terminalsJSON: String

    init(
        socketPath: String, replyJSON: String? = nil,
        terminalsJSON: String = #"{"ok":true,"result":{"terminals":[]}}"#
    ) throws {
        self.socketPath = socketPath
        self.replyJSON = replyJSON
        self.terminalsJSON = terminalsJSON
        unlink(socketPath)

        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Self.posixError("socket") }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
        guard socketPath.utf8.count < pathCapacity else {
            Darwin.close(descriptor)
            throw Self.posixError("socket path")
        }
        socketPath.withCString { source in
            withUnsafeMutablePointer(to: &address.sun_path) { destination in
                let buffer = UnsafeMutableRawPointer(destination).assumingMemoryBound(to: CChar.self)
                strncpy(buffer, source, pathCapacity - 1)
            }
        }

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketPointer in
                Darwin.bind(descriptor, socketPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0, Darwin.listen(descriptor, 2) == 0 else {
            let error = Self.posixError("bind/listen")
            Darwin.close(descriptor)
            unlink(socketPath)
            throw error
        }
        listenerDescriptor = descriptor
    }

    func start() -> Task<String?, Never> {
        Task.detached(priority: .userInitiated) { [self] in
            defer {
                Darwin.close(listenerDescriptor)
                unlink(socketPath)
            }

            return serveConnection()
        }
    }

    private func serveConnection() -> String? {
        var readiness = pollfd(fd: listenerDescriptor, events: Int16(POLLIN), revents: 0)
        guard Darwin.poll(&readiness, 1, 5_000) > 0 else { return nil }

        var clientAddress = sockaddr_un()
        var clientAddressLength = socklen_t(MemoryLayout<sockaddr_un>.size)
        let clientDescriptor = withUnsafeMutablePointer(to: &clientAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketPointer in
                Darwin.accept(listenerDescriptor, socketPointer, &clientAddressLength)
            }
        }
        guard clientDescriptor >= 0 else { return nil }
        defer { Darwin.close(clientDescriptor) }
        // A disconnected CLI must not terminate the host-free test runner.
        guard ignoreSIGPIPE(onAcceptedFixtureSocket: clientDescriptor) else { return nil }

        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = Darwin.read(clientDescriptor, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { return nil }
            pending.append(buffer, count: count)
            guard let newline = pending.firstRange(of: Data([0x0A])) else { continue }
            let lineData = pending.subdata(in: 0..<newline.lowerBound)
            if lineData.range(of: Data(#""debug.terminals""#.utf8)) != nil {
                pending.removeSubrange(0..<newline.upperBound)
                if terminalsJSON.isEmpty {
                    // The CLI gives up on this connection and opens another.
                    while Darwin.read(clientDescriptor, &buffer, buffer.count) > 0 {}
                    return serveConnection()
                }
                guard Self.writeResponse(
                    for: String(decoding: lineData, as: UTF8.self), replyJSON: terminalsJSON, to: clientDescriptor
                ) else { return nil }
                continue
            }
            if replyJSON?.isEmpty == true {
                while Darwin.read(clientDescriptor, &buffer, buffer.count) > 0 {}
                return String(data: lineData, encoding: .utf8)
            }
            guard let line = String(data: lineData, encoding: .utf8),
                  Self.writeResponse(for: line, replyJSON: replyJSON, to: clientDescriptor) else {
                return nil
            }
            return line
        }
    }

    private static func writeResponse(for line: String, replyJSON: String?, to descriptor: Int32) -> Bool {
        guard let data = line.data(using: .utf8),
              let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let requestID = request["id"] as? String,
              let method = request["method"] as? String else {
            return false
        }
        let result: [String: Any]
        switch method {
        case "workspace.group.create":
            result = [
                "group": [
                    "id": "11111111-1111-1111-1111-111111111111",
                    "ref": "workspace_group:1",
                ],
            ]
        case "workspace.group.ungroup":
            result = [
                "group_id": "11111111-1111-1111-1111-111111111111",
                "operation": "dissolved",
                "kept_workspace_count": 2,
            ]
        case "workspace.group.delete":
            result = [
                "group_id": "11111111-1111-1111-1111-111111111111",
                "operation": "closed_workspaces",
                "closed_workspace_count": 2,
            ]
        default:
            result = [:]
        }
        var payload: [String: Any] = ["id": requestID, "ok": true, "result": result]
        if let replyJSON {
            guard let reply = try? JSONSerialization.jsonObject(with: Data(replyJSON.utf8)) as? [String: Any] else {
                return false
            }
            payload = reply.merging(["id": requestID]) { _, id in id }
        }
        guard let encoded = try? JSONSerialization.data(withJSONObject: payload) else { return false }
        let response = encoded + Data([0x0A])
        return response.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(descriptor, base.advanced(by: offset), bytes.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0, errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    private static func posixError(_ operation: String) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(errno),
            userInfo: [NSLocalizedDescriptionKey: "\(operation) failed: \(String(cString: strerror(errno)))"]
        )
    }
}
