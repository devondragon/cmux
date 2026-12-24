import Darwin
import Foundation
import Testing

/// `cmux workspace-group save`, `close`, `saved`, `open`, `delete-saved`, and `delete` of a saved group.
@Suite(.serialized)
struct CLISavedWorkspaceGroupTests {
    enum UnconfirmedCaller: CaseIterable {
        case tmux, screen, zellij, inheritedTTYName, background, noTTY, noSurfaceId
    }

    /// A terminal for the CLI, which becomes its controlling terminal.
    private final class PseudoTerminal {
        let path: String
        var name: String { URL(fileURLWithPath: path).lastPathComponent }
        private let controller: FileHandle
        /// Keeps the terminal open until the CLI has it.
        private let input: FileHandle

        init() throws {
            var (controllerFD, inputFD): (Int32, Int32) = (-1, -1)
            guard openpty(&controllerFD, &inputFD, nil, nil, nil) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            controller = FileHandle(fileDescriptor: controllerFD, closeOnDealloc: true)
            input = FileHandle(fileDescriptor: inputFD, closeOnDealloc: true)
            path = String(cString: try #require(ttyname(inputFD)))
        }

        /// Runs a command in a new session on this terminal, in the foreground or as
        /// a script's background job, and returns its exit status.
        func run(
            _ command: [String], inBackground: Bool, environment: [String: String],
            output: FileHandle, errors: FileHandle
        ) async throws -> Int32 {
            // The first terminal that a session leader opens becomes its controlling
            // terminal. With job control, a background job gets its own process group.
            // The shell reports the end of that job, so only the CLI keeps the error output.
            let script = inBackground
                ? #"exec <"$0" 3>&2 2>/dev/null; set -m; "$@" 2>&3 3>&- & wait $!"#
                : #"exec "$@" <"$0""#
            let command = ["/bin/sh", "-c", script, path] + command
            var actions: posix_spawn_file_actions_t?
            var attributes: posix_spawnattr_t?
            posix_spawn_file_actions_init(&actions)
            posix_spawnattr_init(&attributes)
            defer {
                posix_spawn_file_actions_destroy(&actions)
                posix_spawnattr_destroy(&attributes)
            }
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
            posix_spawn_file_actions_adddup2(&actions, output.fileDescriptor, STDOUT_FILENO)
            posix_spawn_file_actions_adddup2(&actions, errors.fileDescriptor, STDERR_FILENO)
            var arguments = command.map { strdup($0) } + [nil]
            var variables = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
            defer { (arguments + variables).forEach { free($0) } }
            var processID: pid_t = 0
            let code = posix_spawn(&processID, command[0], &actions, &attributes, &arguments, &variables)
            guard code == 0 else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            let spawned = processID
            return await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    var status: Int32 = 0
                    while waitpid(spawned, &status, 0) == -1, errno == EINTR {}
                    // The exit code, or a value no command returns if a signal ended it.
                    continuation.resume(returning: status & 0x7f == 0 ? (status >> 8) & 0xff : -1)
                }
            }
        }
    }

    private static let groupId = "11111111-1111-1111-1111-111111111111"
    private static let windowId = "22222222-2222-2222-2222-222222222222"
    private static let workspaceId = "33333333-3333-3333-3333-333333333333"
    private static let surfaceId = "44444444-4444-4444-4444-444444444444"

    // MARK: save

    @Test(arguments: [["save", "workspace_group:1"], ["save", "--group", "workspace_group:1"]])
    func saveSendsTheGroupAndTheWindow(arguments: [String]) async throws {
        let run = try await run(
            arguments + ["--window", Self.windowId], result: Self.saved(count: 3)
        )

        let params = try run.params(of: "workspace.group.save")
        #expect(params.keys.sorted() == ["group_id", "window_id"])
        #expect(params["group_id"] as? String == "workspace_group:1")
        #expect(params["window_id"] as? String == Self.windowId)
        #expect(run.status == 0)
        #expect(run.output == "OK \(Self.groupId) is saved\nWorkspaces in the saved copy: 3\n")
        #expect(run.errors.isEmpty)
    }

    /// Titles come from terminals, so they stay on one line and carry no escape sequences.
    @Test func saveNamesWhatCannotBeSaved() async throws {
        let result = Self.saved(count: 1, unsaved: ["Remote box", "Cloud\\u001b[2J\\nforged"])
        let run = try await run(["save", "workspace_group:1"], result: result)

        #expect(run.status == 0)
        #expect(run.output == """
        OK \(Self.groupId) is saved
        Workspaces in the saved copy: 1
        These can't be saved:
          Remote box
          Cloud[2Jforged

        """)

        let json = try await self.run(["save", "workspace_group:1", "--json"], result: result)
        let payload = try #require(JSONSerialization.jsonObject(with: Data(json.output.utf8)) as? [String: Any])
        #expect(payload["saved_workspace_count"] as? Int == 1)
        #expect((payload["unsaved_workspaces"] as? [String])?.count == 2)
    }

    @Test(arguments: [["save"], ["save", "workspace_group:1", "--force"], ["save", "one", "two"]])
    func saveTakesOneGroupAndNoForce(arguments: [String]) async throws {
        let run = try await run(arguments, result: "{}")

        #expect(run.request == nil)
        #expect(run.status != 0)
        #expect(run.errors.contains("workspace-group save"))
    }

    // MARK: delete

    @Test(arguments: [
        (["--close-workspaces"], "workspace.group.delete", nil),
        (["--close-workspaces", "--force"], "workspace.group.delete", true),
        (["--close-workspaces", "--", "--force"], "workspace.group.delete", nil),
        // Without `--close-workspaces` it ungroups, which keeps the saved copy.
        (["--force"], "workspace.group.ungroup", nil),
        ([], "workspace.group.ungroup", nil),
    ] as [([String], String, Bool?)])
    func deleteSendsForceOnlyToCloseWorkspaces(flags: [String], method: String, force: Bool?) async throws {
        let run = try await run(["delete", "workspace_group:1"] + flags, result: """
        {"group_id":"\(Self.groupId)","operation":"closed_workspaces","closed_workspace_count":2}
        """)

        let params = try run.params(of: method)
        #expect(params["group_id"] as? String == "workspace_group:1")
        #expect(params["force"] as? Bool == force)
        #expect(params["close_workspaces"] as? Bool == (method == "workspace.group.delete" ? true : nil))
        #expect(run.status == 0)
        #expect(run.output == "OK group deleted (closed 2 workspaces)\n")
    }

    @Test func forceCanComeBeforeTheGroup() async throws {
        let run = try await run(["delete", "--force", "--close-workspaces", "workspace_group:1"], result: "{}")
        let params = try run.params(of: "workspace.group.delete")
        #expect(params["group_id"] as? String == "workspace_group:1")
        #expect(params["force"] as? Bool == true)
    }

    @Test func deleteSaysWhyASavedGroupIsRefused() async throws {
        let message = "This group is saved. Deleting it deletes the saved copy too. Retry with --force."
        let (run, report) = try await reportedRun(
            ["delete", "workspace_group:1", "--close-workspaces"],
            error: #"{"code":"confirmation_required","message":"\#(message)"}"#
        )
        #expect(run.status != 0)
        #expect(run.output.isEmpty)
        #expect(run.errors.contains(message))
        #expect(report == nil)
    }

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

    /// The app leaves this command's own work out once the TTY matches the tab.
    @Test(arguments: [[], ["--window", windowId]])
    func closeSendsTheCallingTabWithItsTTY(flags: [String]) async throws {
        let terminal = try PseudoTerminal()
        let run = try await run(
            ["close", "workspace_group:1"] + flags, replyJSON: #"{"ok":true,"result":{}}"#,
            environment: ["CMUX_SURFACE_ID": Self.surfaceId],
            terminal: terminal
        )

        let params = try run.params(of: "workspace.group.close")
        #expect(params["caller_surface_id"] as? String == Self.surfaceId)
        #expect(params["caller_tty"] as? String == terminal.name)
        #expect(params["window_id"] as? String == flags.last)
        #expect(run.status == 0)
    }

    /// `CMUX_SURFACE_ID` is inherited, so it can name a tab that this command does not run in.
    @Test(arguments: UnconfirmedCaller.allCases)
    func closeLeavesAnUnconfirmedTabOut(example: UnconfirmedCaller) async throws {
        let terminal = try PseudoTerminal()
        var environment = ["CMUX_SURFACE_ID": Self.surfaceId]
        switch example {
        case .tmux: environment["TMUX"] = "/tmp/tmux-501/default,1,0"
        case .screen: environment["STY"] = "1.ttys001.host"
        case .zellij: environment["ZELLIJ"] = "0"
        case .inheritedTTYName:
            for key in ["TTY", "SSH_TTY", "CMUX_TTY_NAME", "CMUX_CLI_TTY_NAME"] { environment[key] = terminal.name }
        case .background, .noTTY: break
        case .noSurfaceId: environment = [:]
        }
        let usesTerminal = example != .noTTY && example != .inheritedTTYName

        let run = try await run(
            ["close", "workspace_group:1"], replyJSON: #"{"ok":true,"result":{}}"#, environment: environment,
            terminal: usesTerminal ? terminal : nil, inBackground: example == .background
        )

        let params = try run.params(of: "workspace.group.close")
        #expect(params["caller_surface_id"] == nil)
        #expect(params["caller_tty"] == nil)
        #expect(run.status == 0)
        #expect(run.errors.isEmpty)
    }

    // MARK: Error reports

    @Test(arguments: [
        (["close", "workspace_group:1"], #"{"code":"needs_confirmation","message":"Static.","data":{"busy":[{"workspace_title":"Secret title","tab_title":"make"}],"unsavable":[{"title":"Secret title"}]}}"#),
        (["open", "Tribe"], #"{"code":"ambiguous_name","message":"Static.","data":{"ids":["Secret title"]}}"#),
        (["close", "workspace_group:1"], #"{"code":"in_progress","message":"Static."}"#),
        (["save", "workspace_group:1"], #"{"code":"nothing_to_save","message":"Static."}"#),
        (["close", "workspace_group:1"], #"{"code":"nothing_to_save","message":"Static."}"#),
        (["close", "workspace_group:1"], #"{"code":"too_many_workspaces","message":"Static."}"#),
        (["close", "workspace_group:1"], #"{"code":"too_many_tabs","message":"Static."}"#),
        (["close", "workspace_group:1"], #"{"code":"changed_while_saving","message":"Static."}"#),
    ])
    func expectedOutcomesAreNotReported(arguments: [String], error: String) async throws {
        let (run, report) = try await reportedRun(arguments, error: error)
        #expect(report == nil)
        #expect(run.status != 0)
        #expect(run.errors.contains("Static."))
        #expect(run.errors.contains("Secret title") == error.contains("Secret title"))
    }

    @Test(arguments: [["saved"], ["open", "Tribe"], ["close", "workspace_group:1"], ["delete-saved", "Tribe"], ["save", "workspace_group:1"]])
    func aStorageErrorIsReportedWithoutItsReason(arguments: [String]) async throws {
        let (run, report) = try await reportedRun(arguments, error: """
        {"code":"storage_error","message":"Static.","data":{"reason":"Can't write \(Self.groupId).json"}}
        """)
        let text = try #require(report)
        #expect(text.contains("storage_error: Static."))
        #expect(!text.contains(Self.groupId))
        #expect(run.errors.contains("Can't write \(Self.groupId).json"))
    }

    @Test func terminalDetailsStayOutOfEveryErrorDescription() {
        var error = CLIError(message: "Static.", v2Code: "needs_confirmation")
        error.terminalDetails = CLIError.TerminalDetails(text: "Secret title")
        var dumped = ""
        dump(error, to: &dumped)
        dump(error as NSError, to: &dumped)
        let bridged = error as NSError
        for text in [
            dumped, String(describing: error), String(reflecting: error), error.localizedDescription,
            bridged.description, bridged.debugDescription, String(describing: bridged.userInfo),
            String(describing: error.terminalDetails), String(reflecting: error.terminalDetails),
        ] {
            #expect(!text.contains("Secret"))
        }
        #expect(error.terminalDetails?.text == "Secret title")
    }

    @Test(arguments: [
        ["save", "workspace_group:1"], ["close", "workspace_group:1"], ["open", "Tribe"], ["delete-saved", "Tribe"],
    ])
    func aTimeoutSaysThatTheWorkMayStillFinish(arguments: [String]) async throws {
        let run = try await run(
            arguments, replyJSON: "", environment: ["CMUXTERM_CLI_RESPONSE_TIMEOUT_SEC": "0.3"]
        )
        #expect(run.request != nil)
        #expect(run.status != 0)
        #expect(run.errors.contains("Command timed out"))
        #expect(run.errors.contains("may still finish"))
        #expect(run.errors.contains("cmux workspace-group saved"))
    }

    @Test(arguments: [
        (nil, nil), ("", nil), (" ", nil), ("0", nil), ("-5", nil), ("soon", nil), ("nan", nil), ("inf", nil),
        ("0.5", 0.5), ("300", 300),
    ] as [(String?, Double?)])
    func onlyAValidTimeoutReplacesACommandsOwn(value: String?, seconds: Double?) {
        var environment: [String: String] = [:]
        environment["CMUXTERM_CLI_RESPONSE_TIMEOUT_SEC"] = value
        #expect(CLIResponseTimeout(environment: environment).seconds == seconds)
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

    @Test func savedShowsOpenInPlaceOfTheDate() async throws {
        let result = """
        {"groups":[
          {"id":"\(Self.groupId)","name":"Tribe","workspace_count":13,
           "saved_at":"2026-12-18T17:00:00Z","readable":true,"open":true},
          {"id":"\(Self.windowId)","name":"Side projects","workspace_count":4,
           "saved_at":"2026-12-19T17:00:00Z","readable":true,"open":false}]}
        """
        let run = try await run(["saved"], result: result)

        #expect(run.output == """
        \(Self.groupId)  Tribe  13 workspaces  Open
        \(Self.windowId)  Side projects  4 workspaces  2026-12-19T17:00:00Z

        """)

        let json = try await self.run(["saved", "--json"], result: result)
        let payload = try #require(JSONSerialization.jsonObject(with: Data(json.output.utf8)) as? [String: Any])
        #expect((payload["groups"] as? [[String: Any]])?.map { $0["open"] as? Bool } == [true, false])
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

    /// Every open group stays saved, so there is nothing to say about it.
    @Test func openDoesNotMentionThatTheGroupStaysSaved() async throws {
        let run = try await run(["open", "Tribe"], result: Self.opened())

        #expect(run.status == 0)
        #expect(run.output == "OK opened \(Self.groupId)\n")
    }

    @Test(arguments: [[], ["--json"]])
    func openFailsWhenTheWorkspacesAreOpenOnTheirOwn(flags: [String]) async throws {
        let run = try await run(
            ["open", "Tribe"] + flags, result: Self.opened(false, openOutsideGroup: true)
        )

        #expect(run.status != 0)
        #expect(!run.output.contains("OK"))
        #expect(run.output.isEmpty == flags.isEmpty)
        #expect(run.errors.contains("already open outside the group"))
    }

    @Test func openFailsWhenNoWorkspaceOpened() async throws {
        let run = try await run(["open", "Tribe"], result: Self.opened(false, missing: ["Docs"]))

        #expect(run.status != 0)
        #expect(run.output.isEmpty)
        #expect(run.errors.contains("didn't open"))
        #expect(run.errors.contains("Docs"))
        #expect(!run.errors.contains("already open outside the group"))
    }

    /// An empty saved group has no workspaces that could be open somewhere else.
    @Test func openDoesNotInventAReason() async throws {
        let run = try await run(["open", "Tribe"], result: Self.opened(false))

        #expect(run.status != 0)
        #expect(run.output.isEmpty)
        #expect(run.errors.contains("didn't open"))
        #expect(!run.errors.contains("already open"))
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

    private static func saved(count: Int, unsaved: [String] = []) -> String {
        let titles = unsaved.map { "\"\($0)\"" }.joined(separator: ",")
        return """
        {"group_id":"\(groupId)","saved_workspace_count":\(count),"unsaved_workspaces":[\(titles)]}
        """
    }

    private static func opened(
        _ opened: Bool = true, missing: [String] = [], openOutsideGroup: Bool = false
    ) -> String {
        let titles = missing.map { "\"\($0)\"" }.joined(separator: ",")
        return """
        {"group_id":"\(groupId)","opened":\(opened),"still_saved":true,
         "open_outside_group":\(openOutsideGroup),"missing_workspaces":[\(titles)]}
        """
    }

    /// Runs a command that fails, with error reporting on, and returns what a
    /// report would have said. Reports stay in a temporary home folder.
    private func reportedRun(_ arguments: [String], error: String) async throws -> (run: Run, report: String?) {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cli-saved-group-report-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let probe = home.appendingPathComponent("probe.txt")
        let run = try await run(arguments, replyJSON: #"{"ok":false,"error":\#(error)}"#, environment: [
            "HOME": home.path,
            "CFFIXED_USER_HOME": home.path,
            "CMUX_BUNDLE_ID": "com.cmuxterm.app.debug.saved-groups",
            "CMUX_CLI_SENTRY_DISABLED": "0",
            "CMUX_CLI_SENTRY_CAPTURE_PROBE_PATH": probe.path,
        ])
        return (run, try? String(contentsOf: probe, encoding: .utf8))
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
        _ arguments: [String], replyJSON: String, environment extra: [String: String],
        terminal: PseudoTerminal? = nil, inBackground: Bool = false
    ) async throws -> Run {
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
        let socketPath = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cli-saved-group-\(suffix).sock").path
        let server = try CLIWorkspaceGroupSafetyMockServer(socketPath: socketPath, replyJSON: replyJSON)
        let requestTask = server.start()

        var environment = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("CMUX_") && !["TMUX", "STY", "ZELLIJ", "TTY", "SSH_TTY"].contains($0.key)
        }
        environment["CMUX_SOCKET_PATH"] = socketPath
        environment["CMUX_CLI_SENTRY_DISABLED"] = "1"
        environment["CMUXTERM_CLI_RESPONSE_TIMEOUT_SEC"] = "2"
        environment.merge(extra) { _, new in new }

        let output = Pipe()
        let errors = Pipe()
        let command = [try BundledCLITestSupport.bundledCLIPath(for: BundleToken.self), "workspace-group"] + arguments
        let status: Int32
        if let terminal {
            status = try await terminal.run(
                command, inBackground: inBackground, environment: environment,
                output: output.fileHandleForWriting, errors: errors.fileHandleForWriting
            )
            try output.fileHandleForWriting.close()
            try errors.fileHandleForWriting.close()
        } else {
            status = try await Self.runWithoutTerminal(
                command, environment: environment, output: output, errors: errors
            )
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

    private static func runWithoutTerminal(
        _ command: [String], environment: [String: String], output: Pipe, errors: Pipe
    ) async throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }

    private final class BundleToken {}
}
