import CmuxCommandPalette

/// Fork: the command palette entry for paired Macs.
extension ContentView {
    static let connectToRemoteMacCommandID = "palette.connectToRemoteMac"

    static func commandPaletteRemoteMacContributions() -> [CommandPaletteCommandContribution] {
        [
            CommandPaletteCommandContribution(
                commandId: connectToRemoteMacCommandID,
                title: { _ in
                    String(localized: "menu.file.connectToRemoteMac", defaultValue: "Connect to Remote dmux Host…")
                },
                subtitle: { _ in String(localized: "settings.section.remoteMacs", defaultValue: "Remote Macs") },
                keywords: ["connect", "remote", "mac", "host", "pair", "laptop"]
            ),
        ]
    }

    static func registerRemoteMacCommandHandlers(_ registry: inout CommandPaletteHandlerRegistry) {
        registry.register(commandId: connectToRemoteMacCommandID) {
            // Later, so the palette is gone before the window appears.
            Task { @MainActor in AppDelegate.shared?.showConnectToRemoteMac() }
        }
    }
}
