import Foundation

/// `cmux workspace-group save`, `close`, `saved`, `open` and `delete-saved`.
///
/// Error reports can include an error's message, so messages here never name a
/// group, workspace, tab or file. Those go in ``CLIError/terminalDetails``.
extension CMUXCLI {
    /// Saving, closing and opening wait for files, and for a scan of the running agents.
    /// A valid timeout in the environment still applies.
    private static var savedWorkspaceGroupTimeout: TimeInterval {
        CLIResponseTimeout(environment: ProcessInfo.processInfo.environment).seconds ?? 120
    }

    /// - Parameter params: The caller's window or workspace.
    func runWorkspaceGroupSave(
        args: [String], params: [String: Any], client: SocketClient, jsonOutput: Bool, idFormat: CLIIDFormat
    ) throws {
        let (group, flags) = try openGroupArgument(args, command: "workspace-group save", flags: ["--json"])
        var params = params
        params["group_id"] = group

        let response = try sendSavedWorkspaceGroupRequest("workspace.group.save", params: params, client: client)
        if jsonOutput || flags.contains("--json") {
            print(jsonString(formatIDs(response, mode: idFormat)))
            return
        }
        let id = CLITerminalText.printable(response["group_id"] as? String ?? group)
        print(String(localized: "cli.savedWorkspaceGroups.isSaved", defaultValue: "OK \(id) is saved"))
        // Earlier workspaces count too, so this does not say that they were saved now.
        if let count = (response["saved_workspace_count"] as? NSNumber)?.intValue {
            print(String(
                localized: "cli.savedWorkspaceGroups.savedCount",
                defaultValue: "Workspaces in the saved copy: \(count)"
            ))
        }
        let unsaved = response["unsaved_workspaces"] as? [String] ?? []
        guard !unsaved.isEmpty else { return }
        print(String(localized: "savedWorkspaceGroups.save.unsavable", defaultValue: "These can't be saved:"))
        unsaved.forEach { print("  \(CLITerminalText.printable($0))") }
    }

    /// - Parameter params: The caller's window or workspace.
    func runWorkspaceGroupClose(
        args: [String], params: [String: Any], client: SocketClient, jsonOutput: Bool, idFormat: CLIIDFormat
    ) throws {
        let (group, flags) = try openGroupArgument(
            args, command: "workspace-group close", flags: ["--force", "--json"]
        )
        var params = params
        params["group_id"] = group
        params["force"] = flags.contains("--force")
        // This command makes its own terminal look busy, so say which one it is.
        if let caller = callerTerminal() {
            params["caller_surface_id"] = caller.surfaceId
            params["caller_tty"] = caller.tty
        }

        let response = try sendSavedWorkspaceGroupRequest("workspace.group.close", params: params, client: client)
        if jsonOutput || args.contains("--json") {
            print(jsonString(formatIDs(response, mode: idFormat)))
            return
        }
        let id = CLITerminalText.printable(response["group_id"] as? String ?? group)
        print(String(
            localized: "cli.savedWorkspaceGroups.closed", defaultValue: "OK closed and saved \(id)"
        ))
    }

    func runWorkspaceGroupSaved(
        args: [String], client: SocketClient, jsonOutput: Bool, idFormat: CLIIDFormat
    ) throws {
        try rejectUnexpectedArguments(
            args, commandName: "workspace-group saved",
            valueOptions: ["--window"], flags: ["--json"], maxPositionals: 0
        )
        let response = try sendSavedWorkspaceGroupRequest("workspace.group.saved", params: [:], client: client)
        if jsonOutput || args.contains("--json") {
            print(jsonString(formatIDs(response, mode: idFormat)))
            return
        }
        let groups = response["groups"] as? [[String: Any]] ?? []
        if groups.isEmpty {
            print(String(localized: "cli.savedWorkspaceGroups.none", defaultValue: "No saved groups"))
        }
        for group in groups {
            var columns = [group["id"] as? String ?? ""]
            if group["readable"] as? Bool == true {
                let count = (group["workspace_count"] as? NSNumber)?.intValue ?? 0
                columns.append(group["name"] as? String ?? "")
                columns.append(String(
                    localized: "savedWorkspaceGroups.picker.workspaceCount", defaultValue: "\(count) workspaces"
                ))
            } else {
                columns.append(String(
                    localized: "savedWorkspaceGroups.picker.unreadable", defaultValue: "Can't be read"
                ))
            }
            if group["open"] as? Bool == true {
                columns.append(String(localized: "savedWorkspaceGroups.picker.open", defaultValue: "Open"))
            } else if let savedAt = group["saved_at"] as? String {
                columns.append(savedAt)
            }
            print(columns.map { CLITerminalText.printable($0) }.joined(separator: "  "))
        }
    }

    /// - Parameter params: The caller's window or workspace.
    func runWorkspaceGroupOpen(
        args: [String], params: [String: Any], client: SocketClient, jsonOutput: Bool, idFormat: CLIIDFormat
    ) throws {
        let command = "workspace-group open"
        let (focus, rest) = try parseOpenFocusFlags(args, command: command)
        let savedGroup = try savedGroupArgument(rest, command: command, flags: ["--current-window", "--json"])
        let flags = rest.prefix { $0 != "--" }
        var params = params
        params["saved_group"] = savedGroup
        // Naming a window asks for that window.
        params["current_window"] = flags.contains("--current-window") || params["window_id"] != nil
        params["focus"] = focus ?? Self.defaultFocusForUserOpen()

        let response = try sendSavedWorkspaceGroupRequest("workspace.group.open_saved", params: params, client: client)
        let isJSON = jsonOutput || flags.contains("--json")
        if isJSON { print(jsonString(formatIDs(response, mode: idFormat))) }

        let opened = response["opened"] as? Bool == true
        let missing = (response["missing_workspaces"] as? [String] ?? []).map { "  \(CLITerminalText.printable($0))" }
        var notes: [String] = []
        if !missing.isEmpty {
            let list = missing.joined(separator: "\n")
            notes.append(String(
                localized: "savedWorkspaceGroups.open.missingWorkspaces",
                defaultValue: "These workspaces are still saved, so you can try again:\n\(list)"
            ))
        }
        guard opened else {
            var failure = CLIError(message: response["open_outside_group"] as? Bool == true
                ? String(
                    localized: "cli.savedWorkspaceGroups.openOutsideGroup",
                    defaultValue: "The group's workspaces are already open outside the group. The group is still saved. To open it, close those workspaces first."
                )
                : String(
                    localized: "socket.savedWorkspaceGroups.openFailed",
                    defaultValue: "The group didn't open. It is still saved. Try again."
                ))
            failure.terminalDetails = Self.terminalDetails(notes)
            throw failure
        }
        guard !isJSON else { return }
        let id = CLITerminalText.printable(response["group_id"] as? String ?? savedGroup)
        print(String(localized: "cli.savedWorkspaceGroups.opened", defaultValue: "OK opened \(id)"))
        notes.forEach { print($0) }
    }

    func runWorkspaceGroupDeleteSaved(
        args: [String], client: SocketClient, jsonOutput: Bool, idFormat: CLIIDFormat
    ) throws {
        let savedGroup = try savedGroupArgument(args, command: "workspace-group delete-saved", flags: ["--json"])
        let response = try sendSavedWorkspaceGroupRequest(
            "workspace.group.delete_saved", params: ["saved_group": savedGroup], client: client
        )
        if jsonOutput || args.prefix(while: { $0 != "--" }).contains("--json") {
            print(jsonString(formatIDs(response, mode: idFormat)))
            return
        }
        let id = CLITerminalText.printable(response["group_id"] as? String ?? savedGroup)
        print(String(localized: "cli.savedWorkspaceGroups.deleted", defaultValue: "OK deleted \(id)"))
    }

    /// The one open group a command names, and its arguments before `--`. Only those can be flags.
    private func openGroupArgument(
        _ args: [String], command: String, flags allowedFlags: Set<String>
    ) throws -> (group: String, flags: [String]) {
        let (groupOption, afterGroup) = parseOption(args, name: "--group")
        let (_, remaining) = parseOption(afterGroup, name: "--window")
        let flags = Array(remaining.prefix { $0 != "--" })
        let hasGroup = groupOption != nil || flags.contains { !$0.hasPrefix("-") }
        try rejectUnexpectedArguments(
            hasGroup ? Array(args.prefix { $0 != "--" }) : args,
            commandName: command,
            valueOptions: ["--group", "--window"],
            flags: allowedFlags,
            maxPositionals: groupOption == nil ? 1 : 0
        )
        guard let group = groupOption ?? firstPositionalArgument(remaining, valueOptions: []) else {
            throw CLIError(message: String(
                localized: "cli.savedWorkspaceGroups.openGroupRequired",
                defaultValue: "\(command) requires a group ID or --group <id>"
            ))
        }
        return (group, flags)
    }

    /// The one saved group a command names, by ID or name.
    private func savedGroupArgument(_ args: [String], command: String, flags: Set<String>) throws -> String {
        try rejectUnexpectedArguments(
            args, commandName: command, valueOptions: ["--window"], flags: flags, maxPositionals: 1
        )
        guard let savedGroup = firstPositionalArgument(args, valueOptions: ["--window"]) else {
            throw CLIError(message: String(
                localized: "cli.savedWorkspaceGroups.savedGroupRequired",
                defaultValue: "\(command) requires the ID or name of a saved group"
            ))
        }
        return savedGroup
    }

    /// The tab in `CMUX_SURFACE_ID` and this command's own terminal. The app
    /// checks that they belong together.
    ///
    /// The variable is inherited, so in tmux or a background script it can name
    /// another tab. TTY names in the environment are inherited too, so only the
    /// open descriptors count. A background job shares its tab's TTY, so this
    /// command must also be in the TTY's foreground process group. Inside tmux,
    /// screen or Zellij nothing is sent: a shell there can report its TTY to
    /// the app for the tab that has focus.
    private func callerTerminal() -> (surfaceId: String, tty: String)? {
        let environment = ProcessInfo.processInfo.environment
        guard let surfaceId = normalizedHandleValue(environment["CMUX_SURFACE_ID"]),
              normalizedHandleValue(environment["TMUX"]) == nil,
              normalizedHandleValue(environment["STY"]) == nil,
              normalizedHandleValue(environment["ZELLIJ"]) == nil,
              let descriptor = [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO].first(where: { ttyname($0) != nil }),
              tcgetpgrp(descriptor) == getpgrp(),
              let tty = normalizedTTYName(ttyname(descriptor).map { String(cString: $0) }) else { return nil }
        return (surfaceId, tty)
    }

    /// Sends a request. An error keeps its message, and what the terminal shows below it is added.
    private func sendSavedWorkspaceGroupRequest(
        _ method: String, params: [String: Any], client: SocketClient
    ) throws -> [String: Any] {
        var data: [String: Any] = [:]
        do {
            return try client.sendV2(
                method: method, params: params, responseTimeout: Self.savedWorkspaceGroupTimeout,
                onErrorData: { data = $0 }
            )
        } catch var error as CLIError {
            switch error.v2Code {
            case "needs_confirmation":
                error.terminalDetails = Self.terminalDetails(closeDetails(data))
            case "ambiguous_name":
                error.terminalDetails = Self.terminalDetails(
                    (data["ids"] as? [String] ?? []).map { "  \(CLITerminalText.printable($0))" }
                )
            case "storage_error":
                error.terminalDetails = Self.terminalDetails([data["reason"] as? String].compactMap { $0 })
            case nil where method != "workspace.group.saved"
                && (error.message == "Command timed out" || error.message == "Relay command timed out"):
                error.terminalDetails = Self.terminalDetails([String(
                    localized: "cli.savedWorkspaceGroups.timedOut",
                    defaultValue: "The app may still finish this. To check, run: cmux workspace-group saved"
                )])
            default: break
            }
            throw error
        }
    }

    private static func terminalDetails(_ lines: [String]) -> CLIError.TerminalDetails? {
        lines.isEmpty ? nil : CLIError.TerminalDetails(text: lines.joined(separator: "\n"))
    }

    private func closeDetails(_ data: [String: Any]) -> [String] {
        let busy = (data["busy"] as? [[String: Any]] ?? []).map { item in
            [item["workspace_title"], item["tab_title"]]
                .compactMap { $0 as? String }
                .map { CLITerminalText.printable($0) }
                .joined(separator: ": ")
        }
        let unsavable = (data["unsavable"] as? [[String: Any]] ?? []).map {
            CLITerminalText.printable($0["title"] as? String ?? "")
        }
        var lines: [String] = []
        if !busy.isEmpty {
            lines.append(String(localized: "savedWorkspaceGroups.close.willStop", defaultValue: "These will stop:"))
            lines += busy.map { "  \($0)" }
        }
        if !unsavable.isEmpty {
            lines.append(String(
                localized: "savedWorkspaceGroups.close.closesUnsaved",
                defaultValue: "These will close without being saved:"
            ))
            lines += unsavable.map { "  \($0)" }
        }
        lines.append(String(
            localized: "cli.savedWorkspaceGroups.forceHint",
            defaultValue: "To close the group anyway, add --force."
        ))
        return lines
    }

    /// The saved group lines of `cmux workspace-group --help`.
    static var savedWorkspaceGroupHelp: String {
        let save = String(
            localized: "cli.savedWorkspaceGroups.help.save",
            defaultValue: "Save a group and keep it open. The saved copy then follows the group."
        )
        let close = String(
            localized: "cli.savedWorkspaceGroups.help.close",
            defaultValue: "Save a group, then close it. Lists work that would stop and closes nothing, unless --force."
        )
        let saved = String(
            localized: "cli.savedWorkspaceGroups.help.saved",
            defaultValue: "List saved groups"
        )
        let open = String(
            localized: "cli.savedWorkspaceGroups.help.open",
            defaultValue: "Open a saved group in a new window, or in the caller's window"
        )
        let delete = String(
            localized: "cli.savedWorkspaceGroups.help.delete",
            defaultValue: "Delete a saved group. Open workspaces stay open."
        )
        let selector = String(
            localized: "cli.savedWorkspaceGroups.help.selector",
            defaultValue: "<saved group> is an ID printed by `saved`, or the group's name."
        )
        return """
          save <group>              \(save)
          close <group> [--force]
                                    \(close)
          saved [--json]            \(saved)
          open <saved group> [--current-window] [--focus|--no-focus]
                                    \(open)
                                    \(openFocusDefaultHelp)
          delete-saved <saved group>
                                    \(delete)
                                    \(selector)
        """
    }
}
