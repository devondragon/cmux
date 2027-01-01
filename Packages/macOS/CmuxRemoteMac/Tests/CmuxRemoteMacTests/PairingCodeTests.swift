import Foundation
import Testing
@testable import CmuxRemoteMac

@Suite struct PairingCodeTests {
    private let host: RemoteMacID
    private let laptop: RemoteMacID
    private let otherMac: RemoteMacID
    private let clock = ManualClock()

    init() throws {
        host = try #require(RemoteMacID(hex: "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"))
        laptop = try #require(RemoteMacID(hex: "202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f"))
        otherMac = try #require(RemoteMacID(hex: "404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f"))
    }

    // MARK: The code

    @Test func codesUseTheWholeAlphabet() {
        let codes = (0..<2_000).map { _ in PairingCode().display }
        var used: Set<Character> = []
        for code in codes {
            let groups = code.split(separator: "-", omittingEmptySubsequences: false)
            #expect(groups.map(\.count) == [4, 4, 4, 4])
            used.formUnion(groups.joined())
        }
        #expect(used == Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ"))
        #expect(Set(codes).count == codes.count)
    }

    @Test(arguments: [
        ("k7qx 92md-4htpw3rc", "K7QX-92MD-4HTP-W3RC"),
        ("K7QX-92MD-4HTP-W3RC", "K7QX-92MD-4HTP-W3RC"),
        ("  K7QX92MD\t4HTPW3RC\n", "K7QX-92MD-4HTP-W3RC"),
        ("OoIi-LlAB-CDEF-GHJK", "0011-11AB-CDEF-GHJK")
    ])
    func typingIsForgiving(typed: String, shown: String) throws {
        let code = try #require(PairingCode(typed: typed))
        #expect(code.display == shown)
        #expect(code == PairingCode(typed: shown))
    }

    @Test func typingTheShownCodeGivesTheSameCode() {
        let code = PairingCode()
        #expect(PairingCode(typed: code.display) == code)
    }

    @Test(arguments: [
        "",
        "K7QX-92MD-4HTP-W3R",
        "K7QX-92MD-4HTP-W3RCC",
        "K7QX-92MD-4HTP-W3RU",
        "K7QX-92MD-4HTP-W3R!",
        // Full-width C, and a dotless i that uppercases to I.
        "K7QX-92MD-4HTP-W3R\u{FF23}",
        "K7QX-92MD-4HTP-W3R\u{131}"
    ])
    func otherTextIsNotACode(typed: String) {
        #expect(PairingCode(typed: typed) == nil)
    }

    // MARK: The proof

    /// Computed with Python's `hmac` and `hashlib.sha256`: the key is `K7QX92MD4HTPW3RC`, and the message is
    /// `b"dmux-pair-v1\0" + role + b"\0" + bytes(range(32)) + bytes(range(32, 64))`.
    @Test(arguments: [
        (PairingCode.Role.laptop, "078d69b9d29678e91e1167446ec273356ca5ea6547fc6091ff30b0b6bd3b4ef1"),
        (PairingCode.Role.host, "8f4b8cf222c8b6f449dfaa97825cf1008154593ef57c7a92256420d3fd42c979")
    ])
    func proofIsFixed(role: PairingCode.Role, expected: String) throws {
        let code = try #require(PairingCode(typed: "K7QX-92MD-4HTP-W3RC"))
        let proof = code.proof(role, host: host, laptop: laptop)
        #expect(proof.map { String(format: "%02x", $0) }.joined() == expected)
        #expect(code.accepts(proof, role: role, host: host, laptop: laptop))
    }

    @Test func proofBindsRoleAndBothKeys() throws {
        let code = try #require(PairingCode(typed: "K7QX-92MD-4HTP-W3RC"))
        let oneCharacterOff = try #require(PairingCode(typed: "K7QX-92MD-4HTP-W3RD"))
        let proof = code.proof(.laptop, host: host, laptop: laptop)

        #expect(code.accepts(proof, role: .laptop, host: host, laptop: laptop))
        #expect(!code.accepts(proof, role: .host, host: host, laptop: laptop))
        #expect(!code.accepts(proof, role: .laptop, host: otherMac, laptop: laptop))
        #expect(!code.accepts(proof, role: .laptop, host: host, laptop: otherMac))
        #expect(!code.accepts(proof, role: .laptop, host: laptop, laptop: host))
        #expect(!oneCharacterOff.accepts(proof, role: .laptop, host: host, laptop: laptop))
    }

    @Test func onlyTheWholeProofIsAccepted() {
        let code = PairingCode()
        let proof = code.proof(.laptop, host: host, laptop: laptop)
        for wrong in [Data(), proof.prefix(1), proof.dropLast(), proof + [0]] {
            #expect(!code.accepts(wrong, role: .laptop, host: host, laptop: laptop))
        }
    }

    // MARK: The offer

    @Test func worksOnce() async {
        let offers = PairingOffers(clock: clock)
        let code = await offers.start()
        let proof = code.proof(.laptop, host: host, laptop: laptop)

        let reply = await offers.redeem(proof, host: host, laptop: laptop)
        #expect(reply == code.proof(.host, host: host, laptop: laptop))
        #expect(await offers.redeem(proof, host: host, laptop: laptop) == nil)
    }

    @Test func onlyOneOfManyAtOnceSucceeds() async {
        let offers = PairingOffers(clock: clock)
        let code = await offers.start()
        let accepted = await withTaskGroup(of: Bool.self) { group in
            for index in 0..<100 {
                let laptop = index.isMultiple(of: 2) ? laptop : otherMac
                let proof = code.proof(.laptop, host: host, laptop: laptop)
                group.addTask { [host] in await offers.redeem(proof, host: host, laptop: laptop) != nil }
            }
            return await group.reduce(into: 0) { $0 += $1 ? 1 : 0 }
        }
        #expect(accepted == 1)
    }

    @Test func wrongProofKeepsTheCode() async {
        let offers = PairingOffers(clock: clock)
        let code = await offers.start()
        let right = code.proof(.laptop, host: host, laptop: laptop)

        #expect(await offers.redeem(PairingCode().proof(.laptop, host: host, laptop: laptop), host: host, laptop: laptop) == nil)
        // The host's own proof, sent back to it.
        #expect(await offers.redeem(code.proof(.host, host: host, laptop: laptop), host: host, laptop: laptop) == nil)
        // A proof that another Mac relays under its own key.
        #expect(await offers.redeem(right, host: host, laptop: otherMac) == nil)
        #expect(await offers.redeem(right, host: host, laptop: laptop) != nil)
    }

    @Test func theDecoyIsNeverAccepted() async {
        let decoy = PairingCode()
        let offers = PairingOffers(lifetime: .seconds(600), clock: clock, decoy: decoy)
        let proof = decoy.proof(.laptop, host: host, laptop: laptop)

        #expect(await offers.redeem(proof, host: host, laptop: laptop) == nil)
        let code = await offers.start()
        #expect(await offers.redeem(proof, host: host, laptop: laptop) == nil)
        // The refusals above left the real code working.
        #expect(await offers.redeem(code.proof(.laptop, host: host, laptop: laptop), host: host, laptop: laptop) != nil)
        #expect(await offers.redeem(proof, host: host, laptop: laptop) == nil)
        _ = await offers.start()
        clock.advance(by: .seconds(600))
        #expect(await offers.redeem(proof, host: host, laptop: laptop) == nil)
    }

    @Test(arguments: [(599, true), (600, false), (601, false)])
    func expires(seconds: Int, works: Bool) async {
        let offers = PairingOffers(clock: clock)
        let proof = await offers.start().proof(.laptop, host: host, laptop: laptop)
        clock.advance(by: .seconds(seconds))
        #expect(await (offers.redeem(proof, host: host, laptop: laptop) != nil) == works)
    }

    @Test func aCodeAfterAnExpiredOneHasItsOwnTenMinutes() async {
        let offers = PairingOffers(clock: clock)
        _ = await offers.start()
        clock.advance(by: .seconds(600))
        let proof = await offers.start().proof(.laptop, host: host, laptop: laptop)
        clock.advance(by: .seconds(599))
        #expect(await offers.redeem(proof, host: host, laptop: laptop) != nil)
    }

    @Test func cancelEndsIt() async {
        let offers = PairingOffers(clock: clock)
        let proof = await offers.start().proof(.laptop, host: host, laptop: laptop)
        await offers.cancel()
        #expect(await offers.redeem(proof, host: host, laptop: laptop) == nil)
    }

    @Test func aNewCodeReplacesTheOld() async {
        let offers = PairingOffers(clock: clock)
        let old = await offers.start().proof(.laptop, host: host, laptop: laptop)
        let new = await offers.start().proof(.laptop, host: host, laptop: laptop)
        #expect(await offers.redeem(old, host: host, laptop: laptop) == nil)
        #expect(await offers.redeem(new, host: host, laptop: laptop) != nil)
    }

    // MARK: Whether there is a code

    @Test func saysWhenACodeBeginsAndEnds() async throws {
        let offers = PairingOffers(clock: clock)
        let states = FirstValue(stream: await offers.states())
        #expect(try await !states.next())

        let code = await offers.start()
        #expect(try await states.next())
        // Neither a wrong proof nor another code is a change, so the next news is the end.
        _ = await offers.redeem(PairingCode().proof(.laptop, host: host, laptop: laptop), host: host, laptop: laptop)
        let second = await offers.start()
        _ = await offers.redeem(code.proof(.laptop, host: host, laptop: laptop), host: host, laptop: laptop)
        #expect(await offers.redeem(second.proof(.laptop, host: host, laptop: laptop), host: host, laptop: laptop) != nil)
        #expect(try await !states.next())

        _ = await offers.start()
        #expect(try await states.next())
        await offers.cancel()
        #expect(try await !states.next())
    }

    @Test func saysWhenACodeExpires() async throws {
        let offers = PairingOffers(clock: clock)
        _ = await offers.start()
        // Someone who asks late hears about it too.
        let states = FirstValue(stream: await offers.states())
        #expect(try await states.next())
        try await clock.waitForSleepers()
        clock.advance(by: .seconds(599))
        // A new code has its own ten minutes.
        _ = await offers.start()
        clock.advance(by: .seconds(1))
        let late = await offers.states()
        #expect(try await FirstValue(stream: late).next())
        try await clock.waitForSleepers()
        clock.advance(by: .seconds(599))
        #expect(try await !states.next())
    }

    // MARK: Printing

    @Test func printingACodeHidesIt() throws {
        let code = try #require(PairingCode(typed: "K7QX-92MD-4HTP-W3RC"))
        let other = try #require(PairingCode(typed: "0123-4567-89AB-CDEF"))
        for text in printed(code) + printed([code]) + printed(Optional(code)) {
            for group in ["K7QX", "92MD", "4HTP", "W3RC"] { #expect(!text.contains(group)) }
        }
        // Equal output for different codes rules out the characters in any other form, such as byte values.
        #expect(printed(code) == printed(other))
        #expect(printed([code]) == printed([other]))
        #expect(Mirror(reflecting: code).children.isEmpty)
    }

    @Test func printingAnOfferHidesItsCode() async {
        let offers = PairingOffers(clock: clock)
        let first = await offers.start().display
        let before = printed(offers)
        _ = await offers.start()
        #expect(printed(offers) == before)
        for text in before {
            for group in first.split(separator: "-") { #expect(!text.contains(group)) }
        }
    }

    private func printed(_ value: some Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return ["\(value)", String(describing: value), String(reflecting: value), dumped]
    }
}
