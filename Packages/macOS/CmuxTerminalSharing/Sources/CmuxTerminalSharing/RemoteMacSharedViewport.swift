import CmuxTerminalSizing
import Foundation

/// Fork: the size this Mac reports for one terminal on one device link.
///
/// Every mirror of a terminal on a link has the same client ID, open together
/// or one after another, and the host keeps one size for that ID. It refuses a
/// report older than the last it saw. So the mirrors share one count, and one
/// size: with a size each, every refresh would resize the terminal again.
public final class RemoteMacSharedViewport: @unchecked Sendable {
    // @unchecked Sendable: the stored values are only touched under `lock`.
    private let lock = NSLock()
    private var count: UInt64 = 0
    private var size: TerminalGridSize?

    /// Creates a count that starts at zero, with no size.
    public init() {}

    /// The generation every current report carries.
    public var generation: UInt64 { lock.withLock { count } }

    /// A mirror's pane changed size: that size is the one to report now.
    func resize(to size: TerminalGridSize) {
        lock.withLock {
            count += 1
            self.size = size
        }
    }

    /// The report to send. `own` is used when no mirror has a size reported.
    func report(own: TerminalGridSize) -> (size: TerminalGridSize, generation: UInt64) {
        lock.withLock {
            let reported = size ?? own
            size = reported
            return (reported, count)
        }
    }

    /// A mirror closed. The next report uses the size of the mirror that sends it.
    func clear() -> UInt64 {
        lock.withLock {
            count += 1
            size = nil
            return count
        }
    }
}
