import Foundation
import Testing
@testable import CmuxSettings

/// The dmux fork sends no analytics or crash reports to upstream's PostHog
/// and Sentry projects unless the user turns telemetry on.
@Suite struct DmuxTelemetryDefaultTests {
    @Test func telemetryIsOffWhenTheUserHasNotChosen() throws {
        let suite = "cmux.tests.telemetry.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(AppCatalogSection().sendAnonymousTelemetry.value(in: defaults) == false)
    }

    @Test func anExplicitOptInIsKept() throws {
        let suite = "cmux.tests.telemetry.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = AppCatalogSection().sendAnonymousTelemetry
        key.set(true, in: defaults)

        #expect(key.value(in: defaults) == true)
    }
}
