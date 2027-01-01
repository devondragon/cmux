import CmuxFoundation
import Foundation
import Testing
@testable import CmuxCloud

/// Fork: how the Tailscale program is asked.
@Suite struct SystemTailscaleStatusProviderTests {
    private actor Commands: CommandRunning {
        private(set) var calls: [[String]] = []

        func run(
            directory: String, executable: String, arguments: [String], timeout: TimeInterval?
        ) async -> CommandResult {
            calls.append([executable] + arguments)
            return CommandResult(stdout: "{}", stderr: nil, exitStatus: 0, timedOut: false, executionError: nil)
        }
    }

    /// The program in Tailscale's app opens the app, and prints an error, unless it is told to be a
    /// command-line tool. In a terminal it finds that out by itself, but dmux isn't started from one.
    @Test func theProgramInTheAppRunsAsACommandLineTool() async throws {
        let commands = Commands()
        let program = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        let status = try await SystemTailscaleStatusProvider(commands: commands, executableOverride: program).statusJSON()
        #expect(status == Data("{}".utf8))
        #expect(await commands.calls == [["/usr/bin/env", "TAILSCALE_BE_CLI=1", program, "status", "--json"]])
    }
}
