import Foundation
import Testing

/// `cmux workspace-group close`, `saved`, `open` and `delete-saved`.
@Suite(.serialized)
struct CLISavedWorkspaceGroupTests {
    private static let groupId = "11111111-1111-1111-1111-111111111111"
    private static let windowId = "22222222-2222-2222-2222-222222222222"
    private static let workspaceId = "33333333-3333-3333-3333-333333333333"

    // MARK: close

    @Test(arguments: [
        (["close", "workspace_group:1"], "workspace_group:1", false),
        (["close", "--group", "workspace_group:1"], "workspace_group:1", false),
        (["close", "workspace_group:1", "--force"], "workspace_group:1", true),
        (["close", "--force", "workspace_group:1"], "workspace_group:1", true),
        (["close", "workspace_group:1", "--", "--force"], "workspace_group:1", false),
        (["close", "--", "--force"], "--force", false),
    ])
    func closeSendsTheGroupAndForce(arguments: [String], group: String, force: Bool) async throws {
        let run = try await run(arguments, result: """
        {"group_id":"\(Self.groupId)","closed_workspace_count":3,"closed_window":false}
        """)

        let params = try run.params(of: "workspace.group.close")
        #expect(params["group_id"] as? String == group)
        #expect(params["force"] as? Bool == force)
        #expect(run.status == 0)
        #expect(run.output.contains("OK"))
        #expect(run.output.contains(Self.groupId))
    }

    @Test func closeRejectsAMisspelledFlagWithoutSendingAnything() async throws {
        let run = try await run(["close", "workspace_group:1", "--forse"], result: "{}")

        #expect(run.request == nil)
        #expect(run.status != 0)
        #expect(run.errors.contains("--forse"))
    }

    @Test func closeUsesTheCallersWindow() async throws {
        let named = try await run(["close", "workspace_group:1", "--window", Self.windowId], result: "{}")
        #expect(try named.params(of: "workspace.group.close")["window_id"] as? String == Self.windowId)

        let inherited = try await run(
            ["close", "workspace_group:1"], result: "{}", environment: ["CMUX_WORKSPACE_ID": Self.workspaceId]
        )
        #expect(try inherited.params(of: "workspace.group.close")["workspace_id"] as? String == Self.workspaceId)
    }

    @Test func closeListsWhatStopsAndWhatCannotBeSaved() async throws {
        let run = try await run(["close", "workspace_group:1"], error: """
        {"code":"needs_confirmation","message":"Nothing was closed.","data":{
          "busy":[
            {"workspace_id":"\(Self.workspaceId)","surface_id":"\(Self.windowId)",
             "workspace_title":"Server","tab_title":"make run"},
            {"workspace_id":"\(Self.workspaceId)","surface_id":"\(Self.groupId)",
             "workspace_title":"Agent\\u001b[2J","tab_title":"claude\\nforged line"}],
          "unsavable":[{"workspace_id":"\(Self.workspaceId)","title":"Remote box"}]}}
        """)

        #expect(run.status != 0)
        #expect(run.output.isEmpty)
        let lines = run.errors.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(run.errors.contains("needs_confirmation"))
        #expect(lines.contains { $0.contains("Server") && $0.contains("make run") })
        // Titles come from terminals, so they stay on one line and carry no escape sequences.
        #expect(lines.contains { $0.contains("Agent[2J") && $0.contains("claudeforged line") })
        #expect(lines.contains { $0.contains("Remote box") })
        #expect(!run.errors.contains("\u{1b}"))
    }

    // MARK: saved

    @Test func savedSaysWhenThereAreNone() async throws {
        let run = try await run(["saved"], result: #"{"groups":[]}"#)

        #expect(try run.params(of: "workspace.group.saved").isEmpty)
        #expect(run.status == 0)
        #expect(run.output == "No saved groups\n")
    }

    @Test func savedListsEveryGroupIncludingUnreadableOnes() async throws {
        let result = """
        {"groups":[
          {"id":"\(Self.groupId)","name":"Tribe","workspace_count":13,
           "saved_at":"2026-12-18T17:00:00Z","readable":true},
          {"id":"\(Self.windowId)","name":null,"workspace_count":null,"saved_at":null,"readable":false}]}
        """
        let run = try await run(["saved"], result: result)

        let lines = run.output.split(separator: "\n").map(String.init)
        try #require(lines.count == 2)
        #expect(lines[0].hasPrefix(Self.groupId))
        #expect(lines[0].contains("Tribe"))
        #expect(lines[0].contains("13 workspaces"))
        #expect(lines[0].contains("2026-12-18T17:00:00Z"))
        #expect(lines[1].hasPrefix(Self.windowId))
        #expect(lines[1].contains("Can't be read"))

        let json = try await self.run(["saved", "--json"], result: result)
        let payload = try #require(JSONSerialization.jsonObject(with: Data(json.output.utf8)) as? [String: Any])
        #expect((payload["groups"] as? [[String: Any]])?.count == 2)
    }

    // MARK: open

    @Test(arguments: [
        ([], false, false),
        (["--current-window"], true, false),
        (["--focus"], false, true),
        (["--current-window", "--focus"], true, true),
        (["--focus", "--no-focus"], false, false),
        // A named window is a place to open the group in.
        (["--window", windowId], true, false),
    ] as [([String], Bool, Bool)])
    func openSendsWhereAndWhetherToFocus(flags: [String], currentWindow: Bool, focus: Bool) async throws {
        let run = try await run(["open", "Side projects"] + flags, result: Self.opened())

        let params = try run.params(of: "workspace.group.open_saved")
        #expect(params["saved_group"] as? String == "Side projects")
        #expect(params["current_window"] as? Bool == currentWindow)
        #expect(params["focus"] as? Bool == focus)
        #expect(params["window_id"] as? String == (flags.contains("--window") ? Self.windowId : nil))
        #expect(run.status == 0)
        #expect(run.output.contains("OK"))
    }

    @Test func openSendsTheCallersWorkspace() async throws {
        let run = try await run(
            ["open", "Tribe", "--current-window"], result: Self.opened(),
            environment: ["CMUX_WORKSPACE_ID": Self.workspaceId]
        )
        #expect(try run.params(of: "workspace.group.open_saved")["workspace_id"] as? String == Self.workspaceId)
    }

    @Test func openNamesWhatIsMissingAndStillSaved() async throws {
        let run = try await run(["open", "Tribe"], result: Self.opened(missing: ["Docs", "API"]))

        #expect(run.status == 0)
        #expect(run.output.contains("OK"))
        #expect(run.output.contains("still saved"))
        #expect(run.output.contains("Docs"))
        #expect(run.output.contains("API"))
    }

    @Test func openSaysWhenTheGroupStaysInTheSavedList() async throws {
        let run = try await run(["open", "Tribe"], result: Self.opened(stillSaved: true))

        #expect(run.status == 0)
        #expect(run.output.contains("OK"))
        #expect(run.output.contains("still in the saved list"))
    }

    @Test(arguments: [[], ["--json"]])
    func openFailsWhenTheWorkspacesAreOpenOnTheirOwn(flags: [String]) async throws {
        let run = try await run(["open", "Tribe"] + flags, result: Self.opened(false, stillSaved: true))

        #expect(run.status != 0)
        #expect(!run.output.contains("OK"))
        #expect(run.output.isEmpty == flags.isEmpty)
        #expect(run.errors.contains("already open outside the group"))
    }

    @Test func openFailsWhenNoWorkspaceOpened() async throws {
        let run = try await run(["open", "Tribe"], result: Self.opened(false, stillSaved: true, missing: ["Docs"]))

        #expect(run.status != 0)
        #expect(run.output.isEmpty)
        #expect(run.errors.contains("didn't open"))
        #expect(run.errors.contains("Docs"))
        #expect(!run.errors.contains("already open outside the group"))
    }

    // MARK: delete-saved and names

    @Test func deleteSavedSendsTheGroup() async throws {
        let run = try await run(["delete-saved", "Tribe"], result: #"{"group_id":"\#(Self.groupId)"}"#)

        let params = try run.params(of: "workspace.group.delete_saved")
        #expect(params.keys.sorted() == ["saved_group"])
        #expect(params["saved_group"] as? String == "Tribe")
        #expect(run.status == 0)
        #expect(run.output.contains(Self.groupId))
    }

    @Test(arguments: ["open", "delete-saved"])
    func sharedNameListsTheIds(command: String) async throws {
        let run = try await run([command, "Tribe"], error: """
        {"code":"ambiguous_name","message":"Several saved groups have that name.",
         "data":{"ids":["\(Self.groupId)","\(Self.windowId)"]}}
        """)

        #expect(run.status != 0)
        let lines = run.errors.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(run.errors.contains("ambiguous_name"))
        #expect(lines.contains(Self.groupId))
        #expect(lines.contains(Self.windowId))
    }

    @Test(arguments: [["open"], ["delete-saved"], ["open", "Side", "projects"], ["delete-saved", "Side", "projects"]])
    func oneSavedGroupIsRequired(arguments: [String]) async throws {
        let run = try await run(arguments, result: "{}")

        #expect(run.request == nil)
        #expect(run.status != 0)
    }

    // MARK: Helpers

    private struct Run {
        let request: [String: Any]?
        let status: Int32
        let output: String
        let errors: String

        func params(of method: String) throws -> [String: Any] {
            let request = try #require(request, Comment(rawValue: errors))
            #expect(request["method"] as? String == method)
            return try #require(request["params"] as? [String: Any])
        }
    }

    private static func opened(_ opened: Bool = true, stillSaved: Bool = false, missing: [String] = []) -> String {
        let titles = missing.map { "\"\($0)\"" }.joined(separator: ",")
        return """
        {"group_id":"\(groupId)","opened":\(opened),"still_saved":\(stillSaved),"missing_workspaces":[\(titles)]}
        """
    }

    private func run(
        _ arguments: [String], result: String, environment: [String: String] = [:]
    ) async throws -> Run {
        try await run(arguments, replyJSON: #"{"ok":true,"result":\#(result)}"#, environment: environment)
    }

    private func run(_ arguments: [String], error: String) async throws -> Run {
        try await run(arguments, replyJSON: #"{"ok":false,"error":\#(error)}"#, environment: [:])
    }

    private func run(
        _ arguments: [String], replyJSON: String, environment extra: [String: String]
    ) async throws -> Run {
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
        let socketPath = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cli-saved-group-\(suffix).sock").path
        let server = try CLIWorkspaceGroupSafetyMockServer(socketPath: socketPath, replyJSON: replyJSON)
        let requestTask = server.start()

        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CMUX_") }
        environment["CMUX_SOCKET_PATH"] = socketPath
        environment["CMUX_CLI_SENTRY_DISABLED"] = "1"
        environment["CMUXTERM_CLI_RESPONSE_TIMEOUT_SEC"] = "2"
        environment.merge(extra) { _, new in new }

        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        process.executableURL = URL(
            fileURLWithPath: try BundledCLITestSupport.bundledCLIPath(for: BundleToken.self)
        )
        process.arguments = ["workspace-group"] + arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        let line = await requestTask.value
        return Run(
            request: try line.map {
                try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
            },
            status: status,
            output: String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
            errors: String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        )
    }

    private final class BundleToken {}
}
