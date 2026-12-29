/// One address of this Mac to type on the other one.
struct RemoteMacsAddress: Identifiable, Equatable {
    /// What to type. The default port is left out.
    let text: String
    /// Says when to use it, or nil when there is nothing to choose.
    let note: String?

    var id: String { text }

    /// The address and its note, for VoiceOver.
    var spoken: String { [text, note].compactMap { $0 }.joined(separator: ", ") }
}
