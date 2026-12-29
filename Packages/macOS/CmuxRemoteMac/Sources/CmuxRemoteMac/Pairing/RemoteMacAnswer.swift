import Foundation

/// The host's answer to a ``RemoteMacHello``. After anything but ``accepted`` the connection closes.
enum RemoteMacAnswer: Codable, Equatable {
    /// The laptop may send requests now.
    case accepted
    /// The laptop is paired. The proof shows that the host has the code too.
    case paired(proof: Data, profile: RemoteMacProfile)
    /// The laptop's pairing is gone.
    case unpaired
    /// The laptop's key is not in the host's list.
    case notPaired
    /// The code is wrong, expired, used or canceled, or there is none. The host doesn't say which.
    case codeNotAccepted
    /// The host can't accept anyone right now.
    case unavailable
    /// The host speaks this version and not the laptop's.
    case unsupportedVersion(Int)
}
