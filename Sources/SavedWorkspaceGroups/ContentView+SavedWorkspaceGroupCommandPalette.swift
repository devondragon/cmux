import AppKit
import CmuxCommandPalette

/// Command palette entries for saved workspace groups.
extension ContentView {
    /// Palette context key indicating that the selected workspace is in a group.
    static let commandPaletteWorkspaceIsInGroupKey = CommandPaletteContextKeys(rawValue: "workspace.isInGroup")
    /// Palette context key indicating that the selected workspace's group is not saved.
    static let commandPaletteWorkspaceGroupCanBeSavedKey = CommandPaletteContextKeys(
        rawValue: "workspace.groupCanBeSaved"
    )
    private static let saveCommandID = "palette.saveWorkspaceGroup"
    private static let closeAndSaveCommandID = "palette.closeAndSaveWorkspaceGroup"
    private static let openSavedCommandID = "palette.openSavedWorkspaceGroup"

    static func commandPaletteSavedWorkspaceGroupContributions() -> [CommandPaletteCommandContribution] {
        let subtitle: (CommandPaletteContextSnapshot) -> String = { _ in
            String(localized: "command.closeWorkspace.subtitle", defaultValue: "Workspace")
        }
        return [
            CommandPaletteCommandContribution(
                commandId: saveCommandID,
                title: { _ in
                    String(localized: "menu.file.saveWorkspaceGroup", defaultValue: "Save Workspace Group")
                },
                subtitle: subtitle,
                keywords: ["save", "keep", "workspace", "group"],
                when: { $0.bool(commandPaletteWorkspaceGroupCanBeSavedKey) }
            ),
            CommandPaletteCommandContribution(
                commandId: closeAndSaveCommandID,
                title: { _ in
                    String(
                        localized: "menu.file.closeAndSaveWorkspaceGroup",
                        defaultValue: "Close and Save Workspace Group"
                    )
                },
                subtitle: subtitle,
                keywords: ["close", "save", "workspace", "group"],
                when: { $0.bool(commandPaletteWorkspaceIsInGroupKey) }
            ),
            CommandPaletteCommandContribution(
                commandId: openSavedCommandID,
                title: { _ in
                    String(
                        localized: "menu.file.openSavedWorkspaceGroup",
                        defaultValue: "Open Saved Workspace Group…"
                    )
                },
                subtitle: subtitle,
                keywords: ["open", "saved", "reopen", "restore", "workspace", "group"]
            ),
        ]
    }

    func registerSavedWorkspaceGroupCommandHandlers(_ registry: inout CommandPaletteHandlerRegistry) {
        // Deferred so the palette is gone before a sheet or window appears.
        registry.register(commandId: Self.saveCommandID) {
            DispatchQueue.main.async {
                if AppDelegate.shared?.saveSelectedWorkspaceGroup(preferredWindow: observedWindow) != true {
                    NSSound.beep()
                }
            }
        }
        registry.register(commandId: Self.closeAndSaveCommandID) {
            DispatchQueue.main.async {
                if AppDelegate.shared?.closeAndSaveSelectedWorkspaceGroup(preferredWindow: observedWindow) != true {
                    NSSound.beep()
                }
            }
        }
        registry.register(commandId: Self.openSavedCommandID) {
            DispatchQueue.main.async {
                AppDelegate.shared?.showOpenSavedWorkspaceGroupPicker(preferredWindow: observedWindow)
            }
        }
    }
}
