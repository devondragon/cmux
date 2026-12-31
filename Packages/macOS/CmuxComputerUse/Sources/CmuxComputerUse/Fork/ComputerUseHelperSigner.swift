import CmuxFoundation
import Foundation

/// The identity that an app requires of its Computer Use helper: one bundle
/// identifier and one Developer ID team.
///
/// cmux accepts only Manaflow's helper, and dmux only the fork's. Neither ever
/// accepts the other's, so each helper keeps its own privacy permissions.
struct ComputerUseHelperSigner: Equatable, Sendable {
    let bundleIdentifier: String
    let teamIdentifier: String

    static let cmux = ComputerUseHelperSigner(
        bundleIdentifier: ComputerUseHelperTrust.bundleIdentifier,
        teamIdentifier: ComputerUseHelperTrust.teamIdentifier
    )
    static let dmux = ComputerUseHelperSigner(
        bundleIdentifier: DmuxIdentity.computerUseHelperBundleIdentifier,
        teamIdentifier: DmuxIdentity.teamIdentifier
    )

    /// The identity that the app with `bundleIdentifier` requires.
    static func forApp(_ bundleIdentifier: String?) -> ComputerUseHelperSigner {
        DmuxIdentity.matches(bundleIdentifier) ? .dmux : .cmux
    }

    /// The code requirement for this identity. The two certificate fields mark a
    /// Developer ID certificate, so an ad-hoc, Apple Development or Distribution
    /// signature doesn't pass.
    var requirementText: String {
        "identifier \"\(bundleIdentifier)\" and anchor apple generic"
            + " and certificate 1[field.1.2.840.113635.100.6.2.6]"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13]"
            + " and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
    }

    /// Helpers of other installed apps to fall back to if the app's own isn't
    /// signed. dmux has none: the helper of an installed cmux has another
    /// identity, and dmux would refuse it.
    func installedCandidates(home: URL) -> [URL] {
        self == .dmux ? [] : ComputerUseHelperTrust.releaseCandidates(home: home)
    }
}
