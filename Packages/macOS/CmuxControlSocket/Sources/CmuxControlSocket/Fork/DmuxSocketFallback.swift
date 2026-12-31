import Darwin

/// Where dmux listens when another account of this Mac already uses its socket.
enum DmuxSocketFallback {
    /// dmux's usual socket, `SocketPathVariant.staging(slug: "dmux")` in CmuxSettings.
    static let socketPath = "/tmp/cmux-staging-dmux.sock"

    /// The path for this account, or nil if another account isn't the reason for the failure.
    static func path(requestedPath: String, stage: String, errnoCode: Int32, userID: uid_t) -> String? {
        guard requestedPath == socketPath, errnoCode == EACCES || errnoCode == EPERM else { return nil }
        switch stage {
        case "open_lock", "existing_path", "stat_existing_path", "unlink", "bind":
            return "/tmp/cmux-staging-dmux-\(userID).sock"
        default:
            return nil
        }
    }
}
