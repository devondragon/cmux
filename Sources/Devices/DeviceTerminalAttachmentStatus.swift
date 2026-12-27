import Foundation
import Observation

/// Pane-owned, in-memory connection notice. Dismissal lasts until this attachment recovers.
@MainActor
@Observable
final class DeviceTerminalAttachmentStatus {
    private(set) var isConnected = false
    private(set) var isConnecting = true
    private(set) var isDismissed = false
    private var hasDisconnected = false
    /// Fork: whether typed input may be sent; also true during a screen refresh.
    @ObservationIgnored var acceptsInput = false
    /// Fork: why the link gave up, so that Retry isn't the only advice.
    private(set) var blockedReason: String?
    @ObservationIgnored var onRetry: (() -> Void)?
    @ObservationIgnored var onChange: (() -> Void)?

    func update(connected: Bool, connecting: Bool) {
        guard isConnected != connected || isConnecting != connecting else { return }
        isConnected = connected
        isConnecting = connecting
        if connected {
            isDismissed = false
            hasDisconnected = false
        } else if !connecting {
            hasDisconnected = true
        }
        onChange?()
    }

    /// Fork: nil once the link tries again.
    func setBlockedReason(_ reason: String?) {
        guard blockedReason != reason || (reason != nil && isConnecting) else { return }
        blockedReason = reason
        if reason != nil { isConnecting = false }
        onChange?()
    }

    func dismiss() {
        isDismissed = true
        onChange?()
    }

    func retry() {
        isDismissed = false
        isConnecting = true
        onRetry?()
        onChange?()
    }

    var presentation: CloudTerminalReconnectOverlayPolicy.Presentation? {
        guard !isConnected, !isDismissed, hasDisconnected else { return nil }
        return .init(
            title: String(localized: "devices.terminal.disconnected.title", defaultValue: "Mac disconnected"),
            detail: blockedReason ?? String(localized: "devices.terminal.disconnected.detail", defaultValue: "Your layout and scrollback are preserved. Retry when the other Mac is available."),
            showsProgress: isConnecting,
            showsReconnectButton: true
        )
    }
}
