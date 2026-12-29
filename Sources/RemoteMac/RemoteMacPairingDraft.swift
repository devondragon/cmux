import Foundation

/// Fork: what the user typed to pair with a host.
///
/// Whoever has the code can pair, so printing or dumping a draft doesn't show it.
struct RemoteMacPairingDraft: Identifiable, Equatable {
    let id = UUID()
    var address = ""
    /// The code as typed. It is emptied as soon as pairing ends.
    var code = ""
    /// Why it didn't work, or nil.
    var problem: String?
    var isPairing = false

    var canPair: Bool {
        !isPairing && [address, code].allSatisfy { $0.contains { !$0.isWhitespace } }
    }
}

extension RemoteMacPairingDraft: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "RemoteMacPairingDraft(hidden)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}
