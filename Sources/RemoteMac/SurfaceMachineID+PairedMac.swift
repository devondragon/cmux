import CmuxRemoteMac
import CmuxSurfaceCatalogModel

/// Fork: machines that are paired Macs.
extension SurfaceMachineID {
    /// The key that names this machine, or nil when it isn't named by a key.
    ///
    /// Macs of an account are named by a UUID, so they are never mistaken for a paired one. The
    /// answer doesn't say that the Mac is still paired.
    var pairedHostID: RemoteMacID? {
        deviceInstance.flatMap { RemoteMacID(hex: $0.deviceID) }
    }
}
