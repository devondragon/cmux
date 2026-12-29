/// What a ``RemoteMacListener`` is doing.
public enum RemoteMacListenerState: Equatable, Sendable {
    /// Nobody can connect, and nothing is about to change that.
    case stopped
    /// Paired Macs can connect to this port.
    case listening(port: UInt16)
    /// Another program uses the port. The listener waits for a new ``RemoteMacListener/start(port:)``.
    case portInUse(UInt16)
    /// Listening failed for the reason in the text. The listener tries again every five seconds.
    case failed(String)
}
