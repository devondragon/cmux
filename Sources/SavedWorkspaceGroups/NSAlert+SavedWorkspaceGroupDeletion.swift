import AppKit

extension NSAlert {
    /// Makes the Delete Group dialog say that the group's saved copy is deleted too.
    ///
    /// That can't be undone, so Return no longer presses Delete. Call it once
    /// the dialog has its text and both buttons, Delete first.
    func warnThatSavedCopyIsDeleted() {
        let warning = String(
            localized: "dialog.deleteGroup.message.savedCopy",
            defaultValue: "Its saved copy is deleted too. You can't undo that."
        )
        informativeText = [informativeText, warning].filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard let delete = buttons.first else { return }
        delete.hasDestructiveAction = true
        delete.keyEquivalent = ""
        window.defaultButtonCell = nil
        window.initialFirstResponder = buttons.last
    }
}
