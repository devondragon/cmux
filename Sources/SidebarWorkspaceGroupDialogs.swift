import AppKit

/// Confirmation dialog for destructive group deletion.
@MainActor
func confirmDeleteWorkspaceGroup(groupName: String, memberCount: Int, deletesSavedCopy: Bool = false) -> Bool {
    workspaceGroupDeletionAlert(groupName: groupName, memberCount: memberCount, deletesSavedCopy: deletesSavedCopy)
        .runCmuxModal() == .alertFirstButtonReturn
}

/// Fork: the dialog itself, so that tests can read it without showing it.
@MainActor
func workspaceGroupDeletionAlert(groupName: String, memberCount: Int, deletesSavedCopy: Bool) -> NSAlert {
    let title = String(
        localized: "dialog.deleteGroup.title",
        defaultValue: "Delete this group?"
    )
    let message: String?
    if memberCount <= 0 {
        message = nil
    } else if memberCount == 1 {
        let format = String(
            localized: "dialog.deleteGroup.message.lone",
            defaultValue: "Delete the group \u{201C}%@\u{201D} and close its workspace?"
        )
        message = String.localizedStringWithFormat(format, groupName)
    } else if memberCount == 2 {
        let format = String(
            localized: "dialog.deleteGroup.message.one",
            defaultValue: "Delete the group \u{201C}%@\u{201D} and close its 2 workspaces?"
        )
        message = String.localizedStringWithFormat(format, groupName)
    } else {
        let format = String(
            localized: "dialog.deleteGroup.message.many",
            defaultValue: "Delete the group \u{201C}%1$@\u{201D} and close its %2$lld workspaces?"
        )
        message = String.localizedStringWithFormat(format, groupName, memberCount)
    }
    let alert = NSAlert()
    alert.messageText = title
    // Fork: saved workspace groups.
    let savedCopyMessage = deletesSavedCopy ? String(
        localized: "dialog.deleteGroup.message.savedCopy",
        defaultValue: "Its saved copy is deleted too. You can't undo that."
    ) : nil
    alert.informativeText = [message, savedCopyMessage].compactMap { $0 }.joined(separator: "\n\n")
    alert.alertStyle = .warning
    alert.addButton(
        withTitle: String(
            localized: "dialog.deleteGroup.confirm",
            defaultValue: "Delete"
        )
    )
    alert.addButton(
        withTitle: String(localized: "common.cancel", defaultValue: "Cancel")
    )
    if deletesSavedCopy, let confirmButton = alert.buttons.first {
        // Fork: Return must not delete the copy.
        confirmButton.hasDestructiveAction = true
        confirmButton.keyEquivalent = ""
    } else if let confirmButton = alert.buttons.first {
        confirmButton.keyEquivalent = "\r"
        confirmButton.keyEquivalentModifierMask = []
        alert.window.defaultButtonCell = confirmButton.cell as? NSButtonCell
        alert.window.initialFirstResponder = confirmButton
    }
    if let cancelButton = alert.buttons.dropFirst().first {
        cancelButton.keyEquivalent = "\u{1b}"
    }
    return alert
}
