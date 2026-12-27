import CMUXMobileCore
import CmuxSurfaceCatalogModel
import Foundation

/// Fork: the account's pairings, for links that have no account. There are none.
///
/// A link to a paired host asks for no grant, because its transport checks the host's key.
@MainActor
final class RemoteMacLinkAuthorization: DeviceLinkAuthorizationSource {
    let pairedDevices: [DevicePairedDevice] = []
    /// Nobody posts this.
    let authorizationDidChangeNotification = Notification.Name("dmux.remoteMac.authorizationDidChange")

    func authorization(
        for instance: SurfaceDeviceInstanceID, route: CmxAttachRoute
    ) -> CmxLegacyTailscaleAuthorizationEvidence? {
        nil
    }
}
