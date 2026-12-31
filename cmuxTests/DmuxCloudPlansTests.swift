import CmuxCloud
import CmuxSettings
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// dmux doesn't sell cmux's plans, but accounts with one can use cmux Cloud.
@Suite("cmux Cloud plans in dmux")
struct DmuxCloudPlansTests {
    @Test func theWelcomeStepNeverOffersAnUpgrade() {
        func step(signedIn: Bool, planKnown: Bool = true, pro: Bool = false, team: Bool = false) -> CloudWelcomeNextStep {
            CloudWelcomeNextStep.resolve(
                isAuthenticated: signedIn, isPlanKnown: planKnown, isPro: pro,
                hasCloudTeamAccess: team, offersPlans: false
            )
        }
        #expect(step(signedIn: false) == .signIn)
        #expect(step(signedIn: true, planKnown: false) == .openCloud)
        #expect(step(signedIn: true) == .openCloud)
        #expect(step(signedIn: true, pro: true) == .enable)
        #expect(step(signedIn: true, team: true) == .enable)
    }

    @Test func theWelcomeCardDoesNotShowByItself() throws {
        let suite = "DmuxCloudPlansTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let policy = ManagedDevicePolicy(defaults: defaults, releaseDomainDefaults: nil, forcedObject: { _, _ in nil })
        for offersPlans in [false, true] {
            #expect(CloudWelcomeWindowController.shouldPresentAutomatically(
                defaults: defaults, appVersion: "0.65.2", policy: policy, offersPlans: offersPlans
            ) == offersPlans)
        }
    }

    @Test func aPlanLimitHasTextButNoButton() {
        let limit = MachineListStatusPresentation(.failed(.requiresPro), offersPlans: false)
        #expect(limit.action == nil)
        #expect(limit.subtitle != nil)
        #expect(MachineListStatusPresentation(.failed(.unreachable), offersPlans: false).action == .retry)
    }
}
