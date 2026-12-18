import Foundation
import Testing
@testable import CmuxSettings

/// `markdown.externalViewerApp` names the app the panel header's open button
/// uses for markdown files. Empty means the macOS default app.
@Suite struct MarkdownExternalViewerAppSettingTests {
    @Test func externalViewerAppDefaultsToEmpty() throws {
        let suite = "cmux.tests.markdownViewerApp.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(MarkdownCatalogSection().externalViewerApp.value(in: defaults) == "")
    }

    @Test func externalViewerAppRoundTrips() throws {
        let suite = "cmux.tests.markdownViewerApp.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = MarkdownCatalogSection().externalViewerApp
        key.set("com.brettterpstra.marked", in: defaults)

        #expect(key.value(in: defaults) == "com.brettterpstra.marked")
    }
}
