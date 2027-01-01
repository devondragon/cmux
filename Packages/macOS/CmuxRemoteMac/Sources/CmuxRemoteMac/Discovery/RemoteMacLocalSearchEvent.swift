/// News from a search of the local network.
public enum RemoteMacLocalSearchEvent: Equatable, Sendable {
    /// All the Macs that are announcing themselves now.
    case candidates([RemoteMacCandidate])
    /// Whether macOS refuses to let the app look.
    case isDenied(Bool)
}
