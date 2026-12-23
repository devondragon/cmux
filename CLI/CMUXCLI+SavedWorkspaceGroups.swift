import Foundation

/// `cmux workspace-group close`, `saved`, `open` and `delete-saved`.
extension CMUXCLI {
    /// Closing and opening wait for files, and for a scan of the running agents.
    private static let savedWorkspaceGroupTimeout: TimeInterval = 120

    /// - Parameter params: The caller's window or workspace.
    func runWorkspaceGroupClose(
        args: [String], params: [String: Any], client: SocketClient, jsonOutput: Bool, idFormat: CLIIDFormat
    ) throws {
        let (groupOption, afterGroup) = parseOption(args, name: "--group")
        let (_, remaining) = parseOption(afterGroup, name: "--window")
        // Only a `--force` before `--` is a flag.
        let flags = remaining.prefix { $0 != "--" }
        let hasGroup = groupOption != nil || flags.contains { !$0.hasPrefix("-") }
        try rejectUnexpectedArguments(
            hasGroup ? Array(args.prefix { $0 != "--" }) : args,
            commandName: "workspace-group close",
            valueOptions: ["--group", "--window"],
            flags: ["--force", "--json"],
            maxPositionals: groupOption == nil ? 1 : 0
        )
        guard let group = groupOption ?? firstPositionalArgument(remaining, valueOptions: []) else {
            throw CLIError(message: String(
                localized: "cli.savedWorkspaceGroups.groupRequired",
                defaultValue: "workspace-group close requires a group ID or --group <id>"
            ))
        }
        var params = params
        params["group_id"] = group
        params["force"] = flags.contains("--force")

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
        let response = try client.sendV2(method: "workspace.group.saved")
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
            if let savedAt = group["saved_at"] as? String { columns.append(savedAt) }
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
        let name = CLITerminalText.printable(savedGroup)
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
            // Nothing is missing, so every workspace was found open without its group.
            notes.insert(missing.isEmpty
                ? String(
                    localized: "savedWorkspaceGroups.open.alreadyOpen",
                    defaultValue: "The workspaces of \"\(name)\" are already open outside the group. The group is still saved. To open it, close those workspaces first."
                )
                : String(
                    localized: "savedWorkspaceGroups.open.alreadyOpen.title",
                    defaultValue: "\"\(name)\" didn't open"
                ), at: 0)
            throw CLIError(message: notes.joined(separator: "\n"))
        }
        if response["still_saved"] as? Bool == true {
            notes.append(String(
                localized: "savedWorkspaceGroups.open.stillListed",
                defaultValue: "\"\(name)\" is open, but it is still in the saved list. Opening it again adds nothing twice."
            ))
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

    /// Sends a request and adds the items an error names to its message, one per line.
    private func sendSavedWorkspaceGroupRequest(
        _ method: String, params: [String: Any], client: SocketClient
    ) throws -> [String: Any] {
        do {
            return try client.sendV2(
                method: method, params: params, responseTimeout: Self.savedWorkspaceGroupTimeout
            )
        } catch let error as CLIError {
            guard let json = error.v2DataJSON,
                  let data = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw error }
            let details: [String]
            switch error.v2Code {
            case "needs_confirmation": details = closeDetails(data)
            case "ambiguous_name":
                details = (data["ids"] as? [String] ?? []).map { "  \(CLITerminalText.printable($0))" }
            default: throw error
            }
            throw CLIError(
                message: ([error.message] + details).joined(separator: "\n"),
                exitCode: error.exitCode,
                v2Code: error.v2Code,
                isStructuredProtocolResponse: true,
                v2Method: method
            )
        }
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
                localized: "savedWorkspaceGroups.close.cannotSave",
                defaultValue: "These can't be saved and won't come back:"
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
