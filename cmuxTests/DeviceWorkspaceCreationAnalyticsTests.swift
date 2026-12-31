import CMUXMobileCore
import CmuxCloud
import CmuxProductAnalytics
import CmuxSurfaceCatalogModel
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Fork: what creating a workspace on another Mac tells cmux's servers.
@MainActor
@Suite struct DeviceWorkspaceCreationAnalyticsTests {
    /// Passes on the features that are reported.
    private struct Sink: AnalyticsEmitting {
        let features: AsyncStream<AnalyticsValue?>.Continuation

        func capture(_ event: String, _ properties: [String: AnalyticsValue]) {
            if event == "cmux_feature_used" { features.yield(properties["feature"]) }
        }
        func identify(userId: String?, alias: String?, properties: [String: AnalyticsValue]) {}
        func setSuperProperties(_ properties: [String: AnalyticsValue]) {}
        func flush() async {}
    }

    @Test(arguments: [false, true])
    func onlyAMacOfTheAccountIsCounted(isPaired: Bool) async throws {
        let suite = "device-creation-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let features = AsyncStream<AnalyticsValue?>.makeStream()
        let analytics = ProductAnalytics(
            isEnabled: true, sink: Sink(features: features.continuation),
            ledger: ProductAnalyticsLedger(defaults: defaults),
            context: ProductAnalyticsContext(appVersion: "1", appBuild: "1", channel: "dev", osVersion: "15.0")
        )
        let machine = SurfaceMachineID.device(SurfaceDeviceInstanceID(
            deviceID: isPaired ? MobileHostAuthorizationTests.newMacID().hex : UUID().uuidString, tag: "tag"
        ))
        let operations = CloudWorkspaceOperationController(isAvailable: { true })
        var created: [SurfaceMachineID] = []
        let creation = DeviceWorkspaceCreationCoordinator(operations: operations, analytics: analytics) { target, _ in
            created.append(target)
        }

        let manager = TabManager(createInitialWorkspace: false)
        #expect(creation.start(on: machine, in: manager))
        await operations.waitForPendingOperations()
        await creation.pairedMacOperations.waitForPendingOperations()
        #expect(created == [machine])
        await analytics.drain()
        features.continuation.finish()
        var reported: [AnalyticsValue?] = []
        for await feature in features.stream { reported.append(feature) }
        #expect(reported == (isPaired ? [] : [.string("devices")]))
    }
}
