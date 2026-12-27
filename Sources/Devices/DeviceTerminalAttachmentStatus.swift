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
    /// Fork: the other Mac is there and doesn't have the terminal, so there is nothing to retry.
    private(set) var isTerminalClosed = false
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

    /// Fork: for a pane with a mirror session, which reports its own progress. Nil once the link tries again.
    func setBlockedReason(_ reason: String?) {
        guard blockedReason != reason || (reason != nil && isConnecting) else { return }
        blockedReason = reason
        if reason != nil { isConnecting = false }
        onChange?()
    }

    /// Fork: for a pane without a mirror session. It replaces all that was shown before.
    func show(_ notice: DeviceWaitingPaneNotice) {
        let reason: String? = switch notice {
        case .connecting, .disconnected: nil
        case .blocked(let reason): reason
        case .terminalClosed:
            String(
                localized: "devices.terminal.closed.detail",
                defaultValue: "This terminal is no longer open on the other Mac."
            )
        }
        let isClosed = notice == .terminalClosed
        let connecting = notice == .connecting
        guard isConnected || isConnecting != connecting || blockedReason != reason || isTerminalClosed != isClosed
        else { return }
        isConnected = false
        isConnecting = connecting
        blockedReason = reason
        isTerminalClosed = isClosed
        if !connecting { hasDisconnected = true }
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
            title: isTerminalClosed // Fork
                ? String(localized: "devices.terminal.closed.title", defaultValue: "Terminal closed")
                : String(localized: "devices.terminal.disconnected.title", defaultValue: "Mac disconnected"),
            detail: blockedReason ?? String(localized: "devices.terminal.disconnected.detail", defaultValue: "Your layout and scrollback are preserved. Retry when the other Mac is available."),
            showsProgress: isConnecting,
            showsReconnectButton: !isTerminalClosed // Fork
        )
    }
}
