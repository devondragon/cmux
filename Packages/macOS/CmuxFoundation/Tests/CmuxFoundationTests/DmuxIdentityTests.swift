import Foundation
import Testing
@testable import CmuxFoundation

@Suite struct DmuxIdentityTests {
    private static let upstreamTeam = "UPSTREAM00"

    @Test func dmuxAcceptsOnlyTheForksTeam() {
        #expect(DmuxIdentity.teamIdentifier != Self.upstreamTeam)
        #expect(
            DmuxIdentity.signingTeam(ofApp: DmuxIdentity.bundleIdentifier, upstream: Self.upstreamTeam)
                == DmuxIdentity.teamIdentifier
        )
    }

    @Test(arguments: ["com.cmuxterm.app", "com.cmuxterm.app.nightly", "com.devondragon.dmux.other", nil])
    func everyOtherAppAcceptsOnlyUpstreamsTeam(bundleIdentifier: String?) {
        #expect(
            DmuxIdentity.signingTeam(ofApp: bundleIdentifier, upstream: Self.upstreamTeam) == Self.upstreamTeam
        )
    }

    /// `cmux sudo` refuses every helper if the ID is malformed.
    @Test func theTeamIdentifierIsWellFormed() {
        #expect(DmuxIdentity.teamIdentifier.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil)
    }
}
