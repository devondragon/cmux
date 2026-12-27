#if DEBUG
import CMUXMobileCore
import CmuxSurfaceCatalogModel
import Foundation

/// Fork: the one host this prototype client may dial, in the form the shared
/// device link asks for. It stands in for the account's pairing store.
@MainActor
final class RemoteMacPrototypeGrant: DeviceLinkAuthorizationSource {
    let instance: SurfaceDeviceInstanceID
    let route: CmxAttachRoute
    private let evidence: CmxLegacyTailscaleAuthorizationEvidence?

    let pairedDevices: [DevicePairedDevice] = []
    let authorizationDidChangeNotification = Notification.Name("cmux.remoteMacPrototype.grantDidChange")

    init(configuration: RemoteMacPrototypeConfiguration) throws {
        guard let instance = configuration.hostInstance else {
            throw RemoteMacPrototypeConfiguration.LoadError.missingHostIdentity
        }
        self.instance = instance
        let loopback = configuration.isLoopback
        route = try CmxAttachRoute(
            id: "remote-mac-prototype",
            kind: loopback ? .debugLoopback : .tailscale,
            endpoint: .hostPort(host: configuration.host, port: configuration.port)
        )
        evidence = loopback ? nil : try CmxLegacyTailscaleAuthorizationEvidence(
            macDeviceID: instance.deviceID, host: configuration.host, port: configuration.port
        )
    }

    func authorization(
        for instance: SurfaceDeviceInstanceID, route: CmxAttachRoute
    ) -> CmxLegacyTailscaleAuthorizationEvidence? {
        instance == self.instance && route == self.route ? evidence : nil
    }
}
#endif
