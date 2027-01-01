import CmuxRemoteMac
import Foundation

/// Fork: what went wrong with a paired host, in words for the user.
extension DeviceLinkFailure {
    /// Explains an error from pairing with a host, connecting to it or removing it.
    ///
    /// - Parameters:
    ///   - hostName: The host's name, or its address while it has no name yet.
    ///   - isPairedMac: Whether the error comes from a link to a paired host. Such a link and an
    ///     account's link share the errors about a host that turns out to be another one.
    /// - Returns: Nil when the error isn't about a paired host.
    static func remoteMac(_ error: any Error, hostName: String, isPairedMac: Bool = true) -> DeviceLinkFailure? {
        switch error {
        case let error as RemoteMacConnectionError:
            return DeviceLinkFailure(
                kind: error.isRetryable ? .transient : .unsupported,
                code: "remote-mac:\(error)",
                message: message(for: error, hostName: hostName)
            )
        case is RemoteMacKeyError:
            return DeviceLinkFailure(kind: .unsupported, code: "remote-mac:key", message: String(
                localized: "remoteMac.error.key",
                defaultValue: "dmux can't use this Mac's pairing key. Unlock the login keychain and try again."
            ))
        case let error as PairedMacStoreError:
            return DeviceLinkFailure(kind: .unsupported, code: "remote-mac:pairings", message: message(for: error))
        case DeviceLinkError.identityMismatch where isPairedMac, DeviceLinkError.identityUnproven where isPairedMac:
            // The key is right, but dmux on the host now goes by another instance tag.
            return DeviceLinkFailure(kind: .identity, code: profileCode, message: String(
                format: String(
                    localized: "remoteMac.error.profile",
                    defaultValue: "Your pairing is for another copy of dmux on %@. To use the one that is running now, pair again with File > Connect to Remote dmux Host."
                ),
                hostName
            ))
        default:
            return nil
        }
    }

    /// Whether the two Macs have to pair again before they can connect.
    var needsPairing: Bool { Self.pairingCodes.contains(code) }

    private static let profileCode = "remote-mac:profile"
    private static let pairingCodes: Set<String> = [profileCode, "remote-mac:\(RemoteMacConnectionError.notPaired)"]

    private static func message(for error: PairedMacStoreError) -> String {
        switch error {
        case .unreadable:
            String(
                localized: "remoteMac.error.pairings",
                defaultValue: "dmux can't read its list of paired Macs."
            )
        case .notSaved:
            String(
                localized: "remoteMac.error.pairingsNotSaved",
                defaultValue: "dmux couldn't save its list of paired Macs. Check that your disk isn't full, then try again."
            )
        }
    }

    private static func message(for error: RemoteMacConnectionError, hostName: String) -> String {
        switch error {
        case .notPaired:
            String(format: String(
                localized: "remoteMac.error.notPaired",
                defaultValue: "This Mac is no longer paired with %@. Pair again with File > Connect to Remote dmux Host."
            ), hostName)
        case .differentKey:
            String(localized: "remoteMac.error.differentKey", defaultValue: "This isn't the Mac you paired with.")
        case .codeNotAccepted:
            String(
                localized: "remoteMac.error.codeNotAccepted",
                defaultValue: "The code wasn't accepted. It may be wrong, expired or already used. Get a new one on the other Mac."
            )
        case .unavailable:
            String(format: String(
                localized: "remoteMac.error.unavailable", defaultValue: "%@ can't accept connections right now."
            ), hostName)
        case .unsupportedVersion:
            String(format: String(
                localized: "remoteMac.error.unsupportedVersion",
                defaultValue: "The versions of dmux on this Mac and %@ can't talk to each other. Update the older one."
            ), hostName)
        case .blockedByPolicy:
            String(
                localized: "remoteMac.error.blockedByPolicy",
                defaultValue: "Your organization doesn't allow connecting to other Macs."
            )
        case .addressNotAllowed:
            String(format: String(
                localized: "remoteMac.error.addressNotAllowed",
                defaultValue: "The address of %@ isn't on your local network or Tailscale."
            ), hostName)
        case .thisMac:
            String(localized: "remoteMac.error.thisMac", defaultValue: "This address leads back to this Mac.")
        case .unreachable:
            String(format: String(
                localized: "remoteMac.error.unreachable",
                defaultValue: "Couldn't reach %@. Check that it's awake and that dmux there allows connections from your other Macs."
            ), hostName)
        }
    }
}
