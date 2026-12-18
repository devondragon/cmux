import Testing
@testable import CmuxSettingsUI

/// The Markdown Viewer App picker (DMX-1) lists "System default", then the
/// installed markdown apps, and keeps a saved app visible when it is missing.
@Suite struct MarkdownViewerAppChoicesTests {
    @Test func installedAppsAreDedupedSortedAndExcludeTheRunningApp() {
        let choices = MarkdownViewerAppChoices.installedChoices(
            from: [
                .init(bundleIdentifier: "com.apple.TextEdit", displayName: "TextEdit"),
                .init(bundleIdentifier: "com.brettterpstra.marked", displayName: "Marked"),
                .init(bundleIdentifier: "com.devondragon.dmux", displayName: "dmux"),
                .init(bundleIdentifier: "com.apple.TextEdit", displayName: "TextEdit"),
            ],
            excludingBundleIdentifier: "com.devondragon.dmux"
        )

        #expect(choices.map(\.bundleIdentifier) == ["com.brettterpstra.marked", "com.apple.TextEdit"])
        #expect(choices.allSatisfy { $0.isInstalled })
    }

    @Test func aSavedAppThatIsNotInstalledStaysListed() {
        let installed = [MarkdownViewerAppChoice(bundleIdentifier: "com.apple.TextEdit", displayName: "TextEdit")]

        let choices = MarkdownViewerAppChoices.pickerChoices(installed: installed, saved: "com.example.gone")

        #expect(choices.map(\.bundleIdentifier) == ["com.apple.TextEdit", "com.example.gone"])
        #expect(choices.last?.isInstalled == false)
    }

    @Test func anEmptyOrInstalledSavedValueAddsNothing() {
        let installed = [MarkdownViewerAppChoice(bundleIdentifier: "com.apple.TextEdit", displayName: "TextEdit")]

        #expect(MarkdownViewerAppChoices.pickerChoices(installed: installed, saved: "").count == 1)
        #expect(MarkdownViewerAppChoices.pickerChoices(installed: installed, saved: "com.apple.TextEdit").count == 1)
    }
}
