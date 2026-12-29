import CmuxRemoteMac
import Network
import Testing

@Suite struct RemoteMacTailscaleNameTests {
    private static let address = "100.101.102.103"
    private static let full = "studio.tail1234.ts.net"
    private let mine = NWEndpoint.Host(address)
    private let other = NWEndpoint.Host("192.168.1.5")

    private func find(_ names: FakeNames) async -> String? {
        await RemoteMacTailscaleName(resolver: names).find(for: Self.address)
    }

    @Test(arguments: [full, full + "."])
    func shortNameIsUsedWhenItLeadsBack(answer: String) async {
        // It may have other addresses too, for example in IPv6.
        let names = FakeNames(name: answer, hosts: ["studio": ["fd7a:115c:a1e0::1", mine], Self.full: [mine]])
        #expect(await find(names) == "studio")
        #expect(await names.questions == [Self.address, "studio"])
    }

    /// Another Mac on the local network can have the same short name.
    @Test(arguments: [full, full + "."])
    func fullNameIsUsedWhenTheShortOneLeadsElsewhere(answer: String) async {
        let names = FakeNames(name: answer, hosts: ["studio": [other], Self.full: [mine]])
        #expect(await find(names) == Self.full)
        #expect(await names.questions == [Self.address, "studio", Self.full])
    }

    @Test func fullNameIsUsedWhenTheShortOneIsUnknown() async {
        #expect(await find(FakeNames(name: Self.full, hosts: [Self.full: [mine]])) == Self.full)
    }

    @Test func aNameThatDoesNotLeadBackIsNotUsed() async {
        #expect(await find(FakeNames(name: Self.full, hosts: ["studio": [other], Self.full: [other]])) == nil)
        #expect(await find(FakeNames(name: Self.full)) == nil)
    }

    @Test func anAddressWithoutANameHasNone() async {
        let names = FakeNames(name: nil, hosts: ["studio": [mine]])
        #expect(await find(names) == nil)
        #expect(await names.questions == [Self.address])
    }

    @Test func aNameWithOneLabelIsLookedUpOnce() async {
        let names = FakeNames(name: "studio", hosts: ["studio": [other]])
        #expect(await find(names) == nil)
        #expect(await names.questions == [Self.address, "studio"])
    }

    /// The name server can answer anything. Only what the other Mac accepts is offered.
    @Test(arguments: ["", ".", "my studio.ts.net", "studio:5000.ts.net", "studio:5000", "stüdio.ts.net", address])
    func whatCannotBeTypedAsANameIsNotUsed(answer: String) async {
        let parts = [answer, String(answer.prefix { $0 != "." })]
        let names = FakeNames(name: answer, hosts: Dictionary(parts.map { ($0, [mine]) }, uniquingKeysWith: { first, _ in first }))
        #expect(await find(names) == nil)
        #expect(await names.questions == [Self.address])
    }

    @Test func textThatIsNoAddressIsNotLookedUp() async {
        let names = FakeNames(name: Self.full, hosts: ["studio": [mine]])
        #expect(await RemoteMacTailscaleName(resolver: names).find(for: "studio") == nil)
        #expect(await names.questions.isEmpty)
    }
}
