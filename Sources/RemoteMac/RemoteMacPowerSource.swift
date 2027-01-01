import Foundation
import IOKit.ps
import notify

/// Fork: whether this Mac is on power.
struct RemoteMacPowerSource: Sendable {
    /// - Returns: Whether the Mac is on power now, and then after each change. A Mac without a battery
    ///   always is, unless it runs on a battery backup.
    func changes() -> AsyncStream<Bool> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            // macOS announces the change on a queue, and the handler only reads the new value.
            let queue = DispatchQueue(label: "com.devondragon.dmux.remote-mac.power", qos: .utility)
            var token = NOTIFY_TOKEN_INVALID
            notify_register_dispatch(kIOPSNotifyPowerSource, &token, queue) { _ in continuation.yield(isOnPower) }
            continuation.onTermination = { [token] _ in notify_cancel(token) }
            // Read last, so no change is missed.
            queue.async { continuation.yield(isOnPower) }
        }
    }

    private var isOnPower: Bool {
        // Unlike its declaration says, this is NULL after an error. Then the Mac may sleep as usual.
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        return IOPSGetProvidingPowerSourceType(info).takeUnretainedValue() as String == kIOPMACPowerKey
    }
}
