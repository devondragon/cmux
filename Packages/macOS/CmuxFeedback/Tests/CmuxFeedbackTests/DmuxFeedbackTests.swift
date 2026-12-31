import CmuxFoundation
import Foundation
import Testing

@testable import CmuxFeedback

@Suite("Feedback in dmux")
struct DmuxFeedbackTests {
    @MainActor
    @Test func dmuxOpensItsIssuesPage() {
        var opened: [URL] = []
        #expect(DmuxFeedback.openIssuesPage(appBundleIdentifier: DmuxIdentity.bundleIdentifier) { opened.append($0) })
        #expect(opened == [DmuxLinks.issues])
    }

    @MainActor
    @Test(arguments: ["com.cmuxterm.app", nil])
    func otherAppsKeepTheComposer(bundleIdentifier: String?) {
        var opened: [URL] = []
        #expect(!DmuxFeedback.openIssuesPage(appBundleIdentifier: bundleIdentifier) { opened.append($0) })
        #expect(opened.isEmpty)
    }

    /// The upload has no address in dmux, not even one from the environment.
    @Test func dmuxHasNoUploadEndpoint() {
        let settings = FeedbackComposerSettings()
        let override = [settings.endpointEnvironmentKey: "https://example.invalid/feedback"]
        for environment in [[:], override] {
            #expect(settings.endpointURL(environment: environment, appBundleIdentifier: DmuxIdentity.bundleIdentifier) == nil)
            #expect(settings.endpointURL(environment: environment, appBundleIdentifier: "com.cmuxterm.app") != nil)
        }
    }
}
