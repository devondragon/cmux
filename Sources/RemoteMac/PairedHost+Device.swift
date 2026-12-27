import CMUXMobileCore
import CmuxRemoteMac
import CmuxSurfaceCatalogModel
import Foundation

/// Fork: a paired host as the device that mirroring knows.
extension PairedHost {
    /// How the surface catalog and saved panes name this host.
    ///
    /// The host proves this ID on every connection, so no other Mac can take its place. The tag is
    /// the host's own claim and can only tell apart what belongs to this key.
    var deviceInstance: SurfaceDeviceInstanceID {
        SurfaceDeviceInstanceID(deviceID: id.hex, tag: profile.instanceTag)
    }

    /// The host as a row that mirroring may connect to at any time.
    ///
    /// The route names the host's key and not its address. Its kind makes the shared client leave
    /// authorization to the transport and send no token. No Iroh connection is made.
    func directoryRecord() throws -> DeviceDirectoryRecord {
        let route = try CmxAttachRoute(
            id: "paired-mac",
            kind: .iroh,
            endpoint: .peer(identity: CmxIrohPeerIdentity(endpointID: id.hex), pathHints: [])
        )
        return DeviceDirectoryRecord(
            instance: deviceInstance,
            deviceName: profile.name,
            platform: "mac",
            bundleID: nil,
            presenceState: .unknown,
            isPaired: true,
            lastSeenAt: nil,
            routes: [route],
            ownerUserID: nil,
            // The host's key is the trust here. There is no account to compare.
            accountTrust: .sameAccount
        )
    }
}
