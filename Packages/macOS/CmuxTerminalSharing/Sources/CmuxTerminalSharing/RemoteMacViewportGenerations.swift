import Foundation

/// Fork: the viewport generation of one terminal on one device link.
///
/// The host orders size reports by client ID and refuses one older than the
/// last it saw. Every mirror of a terminal on a link has the same client ID,
/// open together or one after another, so they count together.
public final class RemoteMacViewportGenerations: @unchecked Sendable {
    // @unchecked Sendable: `value` is only touched under `lock`.
    private let lock = NSLock()
    private var value: UInt64 = 0

    /// Creates a count that starts at zero.
    public init() {}

    /// The generation every current report carries.
    public var current: UInt64 { lock.withLock { value } }

    /// Moves to the next generation and returns it.
    @discardableResult
    public func advance() -> UInt64 {
        lock.withLock {
            value += 1
            return value
        }
    }
}
