import CmuxCloud
import CmuxCore
import Foundation
import Testing

/// People use dmux and cmux with the same server. Neither may replace the other's
/// cmux-tui there, stop its daemon or show its terminals.
@Suite struct DmuxSSHServerNamesTests {
    private func connection(isDmux: Bool) -> SSHTuiConnection {
        SSHTuiConnection(
            configuration: WorkspaceRemoteConfiguration(
                destination: "example.invalid", port: nil, identityFile: nil, sshOptions: [],
                localProxyPort: nil, relayPort: nil, relayID: nil, relayToken: nil,
                localSocketPath: nil, terminalStartupCommand: nil
            ),
            environment: ["PATH": "/usr/bin"],
            isDmux: isDmux
        )
    }

    /// The carrier, the restart of an old daemon and the browser proxy.
    private func launches(_ connection: SSHTuiConnection) -> [[String]] {
        [
            connection.arguments(stateDirectory: "/state", deviceName: "mac"),
            connection.arguments(stateDirectory: "/state", deviceName: "mac", upgrade: true),
            connection.browserArguments(stateDirectory: "/state"),
        ]
    }

    private func value(of option: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: option).map { arguments[$0 + 1] }
    }

    @Test func dmuxHasItsOwnProgramAndSession() {
        let connection = connection(isDmux: true)
        #expect(connection.session == "dmux")
        for arguments in launches(connection) {
            #expect(value(of: "--session", in: arguments) == "dmux")
            #expect(value(of: "--remote-binary", in: arguments) == "~/.local/bin/dmux-tui")
        }
    }

    @Test func otherAppsKeepTheNamesOfCmux() {
        let connection = connection(isDmux: false)
        #expect(connection.session == "cmux")
        for arguments in launches(connection) {
            #expect(value(of: "--session", in: arguments) == "cmux")
            #expect(!arguments.contains("--remote-binary"))
        }
    }

    /// Saved workspaces find their server by this value.
    @Test func theNamesAreNotPartOfTheMachineID() {
        #expect(connection(isDmux: true).id == connection(isDmux: false).id)
    }
}
