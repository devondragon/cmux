import AppKit

/// Shows the saved workspace group dialogs as sheets, or as alerts when no window can host one.
@MainActor
struct SavedWorkspaceGroupDialogs: SavedWorkspaceGroupPrompting {
    /// Shows a dialog only if a window can host its sheet now, and otherwise
    /// answers as if the user had canceled.
    ///
    /// Set it for a client's request. An alert without a window stops the main
    /// queue until someone clicks, and later requests wait for that queue. Delete
    /// Group asks its question without a sheet, so this does not apply to it.
    var showsOnlySheets = false

    func confirmClose(_ review: SavedWorkspaceGroupCloseReview, in window: NSWindow?) async -> Bool {
        let content = CmuxAlertContent.scrollingAll(closeDetails(for: review))
        return await run(closeAlert(for: review), content: content, in: window) == .alertFirstButtonReturn
    }

    func confirmDeleteGroup(name: String, memberCount: Int, deletesSavedCopy: Bool, remoteNote: String?) -> Bool {
        confirmDeleteWorkspaceGroup(
            groupName: name, memberCount: memberCount, deletesSavedCopy: deletesSavedCopy, remoteNote: remoteNote
        )
    }

    func confirmDelete(_ rows: [SavedWorkspaceGroupPickerRow], in window: NSWindow?) async -> Bool {
        let content = CmuxAlertContent(informativeText: deleteDetails(for: rows))
        return await run(deleteAlert(for: rows), content: content, in: window) == .alertFirstButtonReturn
    }

    func show(_ message: SavedWorkspaceGroupMessage, in window: NSWindow?) async {
        let alert = NSAlert()
        alert.messageText = message.title
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "common.ok", defaultValue: "OK"))
        _ = await run(alert, content: .scrollingAll(message.text), in: window)
    }

    /// The close dialog without its details.
    func closeAlert(for review: SavedWorkspaceGroupCloseReview) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(
            localized: "savedWorkspaceGroups.close.title",
            defaultValue: "Close and save \"\(review.groupName)\"?"
        )
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(
            localized: "savedWorkspaceGroups.close.confirm", defaultValue: "Close and Save"
        )).keyEquivalent = "\r"
        addCancelButton(to: alert)
        return alert
    }

    /// Lists the tabs that will stop, by workspace, and the workspaces that will close without being saved.
    func closeDetails(for review: SavedWorkspaceGroupCloseReview) -> String {
        var sections: [String] = []
        if !review.busy.isEmpty {
            var workspaceIds: [UUID] = []
            for item in review.busy where !workspaceIds.contains(item.workspaceId) {
                workspaceIds.append(item.workspaceId)
            }
            let lines = workspaceIds.map { id in
                let items = review.busy.filter { $0.workspaceId == id }
                let workspaceTitle = items[0].workspaceTitle
                let tabs = items.map(\.tabTitle).joined(separator: ", ")
                return tabs == workspaceTitle ? "• \(workspaceTitle)" : "• \(workspaceTitle): \(tabs)"
            }
            let heading = String(
                localized: "savedWorkspaceGroups.close.willStop", defaultValue: "These will stop:"
            )
            sections.append(([heading] + lines).joined(separator: "\n"))
        }
        if !review.unsavable.isEmpty {
            let heading = String(
                localized: "savedWorkspaceGroups.close.closesUnsaved",
                defaultValue: "These will close without being saved:"
            )
            sections.append(([heading] + review.unsavable.map { "• \($0.title)" }).joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }

    /// Says what deleting the copies of these groups leaves open.
    func deleteDetails(for rows: [SavedWorkspaceGroupPickerRow]) -> String {
        if rows.contains(where: \.isOpen) {
            return String(
                localized: "savedWorkspaceGroups.delete.message.open",
                defaultValue: "You can't undo this. Groups that are open stay open and are no longer saved."
            )
        }
        return String(
            localized: "savedWorkspaceGroups.delete.message",
            defaultValue: "You can't undo this. Workspaces that are open stay open."
        )
    }

    private func deleteAlert(for rows: [SavedWorkspaceGroupPickerRow]) -> NSAlert {
        let alert = NSAlert()
        if rows.count > 1 {
            alert.messageText = String(
                localized: "savedWorkspaceGroups.delete.title.several",
                defaultValue: "Delete the selected saved groups?"
            )
        } else if let name = rows.first?.name {
            alert.messageText = String(
                localized: "savedWorkspaceGroups.delete.title.named",
                defaultValue: "Delete the saved group \"\(name)\"?"
            )
        } else {
            alert.messageText = String(
                localized: "savedWorkspaceGroups.delete.title.unreadable",
                defaultValue: "Delete the saved group that can't be read?"
            )
        }
        alert.alertStyle = .warning
        // Return must not delete anything.
        let delete = alert.addButton(
            withTitle: String(localized: "dialog.deleteGroup.confirm", defaultValue: "Delete")
        )
        delete.hasDestructiveAction = true
        delete.keyEquivalent = ""
        addCancelButton(to: alert)
        return alert
    }

    private func addCancelButton(to alert: NSAlert) {
        alert.addButton(withTitle: String(localized: "common.cancel", defaultValue: "Cancel"))
            .keyEquivalent = "\u{1b}"
    }

    private func run(
        _ alert: NSAlert, content: CmuxAlertContent, in window: NSWindow?
    ) async -> NSApplication.ModalResponse {
        let host = window.flatMap { $0.isVisible ? $0 : nil } ?? NSApp.cmuxMainWindowForModalPresentation()
        guard let host, host.attachedSheet == nil else {
            if showsOnlySheets { return .cancel }
            content.apply(to: alert, presentingWindow: nil)
            return alert.runModal()
        }
        content.apply(to: alert, presentingWindow: host)
        return await SavedWorkspaceGroupSheet(alert: alert, host: host).run()
    }
}
