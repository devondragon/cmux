import Foundation
import Testing

/// Fork: making a workspace in a group can take as long as another Mac needs, up to 30 seconds. The CLI waits longer
/// for that than for other answers. If it gave up before, the user would run the command again and get two.
@Suite(.serialized)
struct CLIGroupWorkspaceTimeoutTests {
    private final class BundleToken {}

    enum Command: CaseIterable, Sendable {
        case create, createInGroup, newInGroup

        var arguments: [String] {
            let group = "7B0E1C5A-3A2F-4C0B-9C55-0F4B0C9D5E11"
            return switch self {
            case .create: ["workspace", "create", "--name", "docs"]
            case .createInGroup: ["workspace", "create", "--name", "docs", "--group", group]
            case .newInGroup: ["workspace-group", "new-workspace", group]
            }
        }

        var method: String { self == .newInGroup ? "workspace.group.new_workspace" : "workspace.create" }
    }

    @Test(arguments: Command.allCases)
    func onlyAWorkspaceInAGroupMayTakeLonger(_ command: Command) throws {
        let home = URL(fileURLWithPath: "/tmp/cmxh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let method = command.method
        let server = try UnixSocketResponder(
            path: home.appendingPathComponent("s.sock").path,
            responses: [#"{"ok": true, "result": {"workspace_id": "w", "workspace_ref": "workspace:7"}}"#],
            onRequest: { line in
                // The answer is late, by twice the time that the CLI waits for any other one.
                if line.contains(method) { Thread.sleep(forTimeInterval: 2) }
            }
        )
        defer { server.stop() }
        var environment = BundledCLITestSupport.hermeticCLIEnvironment(home: home)
        environment["CMUX_SOCKET_PATH"] = server.path
        environment["CMUXTERM_CLI_RESPONSE_TIMEOUT_SEC"] = "1"

        let result = SSHStartupManualReconnectTests.runProcess(
            executablePath: try BundledCLITestSupport.bundledCLIPath(for: BundleToken.self),
            arguments: command.arguments, environment: environment, timeout: 20
        )
        let output = Comment(rawValue: result.stdout + result.stderr)
        #expect(!result.timedOut, output)
        #expect(server.receivedRequests.count { $0.contains(method) } == 1, output)
        if command == .create {
            #expect(result.status != 0, output)
            #expect(result.stderr.contains("timed out"), output)
        } else {
            #expect(result.status == 0, output)
            #expect(result.stdout.contains("OK workspace:7"), output)
        }
    }
}
