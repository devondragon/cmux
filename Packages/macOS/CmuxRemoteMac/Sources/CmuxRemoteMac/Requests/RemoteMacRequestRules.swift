/// The requests that a paired Mac may send to the host.
///
/// A request is allowed only if its method is listed and every parameter it
/// carries is listed for that method. Everything else is refused, so a new
/// method or parameter stays closed until someone adds it here. The rules don't
/// limit what a paired Mac can type into a terminal.
public struct RemoteMacRequestRules: Sendable {
    private static let surface: Set<String> = ["workspace_id", "surface_id"]
    private static let viewer: Set<String> = surface.union([
        "client_id", "viewport_columns", "viewport_rows", "viewport_generation",
        "device_kind", "device_name", "device_id"
    ])

    /// Each allowed method with the names of the parameters it may carry.
    static let parameters: [String: Set<String>] = [
        "mobile.host.status": [],
        "mobile.events.probe": ["client_id", "stream_id"],
        "mobile.events.subscribe": ["client_id", "stream_id", "topics"],
        "mobile.sync.fetch": ["collections"],
        "mobile.terminal.create": ["workspace_id"],
        "mobile.terminal.close": surface,
        "mobile.terminal.rename": ["surface_id", "title"],
        "mobile.terminal.input": surface.union(["text", "client_id"]),
        "mobile.terminal.replay": viewer,
        "mobile.terminal.viewport": viewer.union(["counts_override", "clear"]),
        "mobile.terminal.reattach": viewer.union(["as_viewer"]),
        "mobile.terminal.size_policy.set": surface.union(["policy"]),
        "mobile.terminal.participant.disconnect": surface.union(["participant_id", "client_id"]),
        "workspace.create": ["title", "focus", "group_id"],
        "workspace.close": ["workspace_id"],
        "workspace.action": ["workspace_id", "action", "title"],
        "device.workspace.layout": ["workspace_id"],
        "device.workspace.layout.apply": ["workspace_id", "request_id", "base_revision", "layout"],
        "device.workspace.terminal.create": ["workspace_id", "request_id", "source_surface_id", "direction"],
        "notification.feed.list": [],
        "notification.feed.mark_read": ["notification_ids"]
    ]

    private let eventTopics: Set<String>

    /// Creates the rules.
    ///
    /// - Parameter eventTopics: The only event topics a paired Mac may subscribe to.
    public init(eventTopics: Set<String>) {
        self.eventTopics = eventTopics
    }

    /// Whether a paired Mac may send this request.
    ///
    /// - Parameters:
    ///   - method: The method name, compared exactly as received.
    ///   - params: The request's parameters, as decoded from JSON.
    public func allows(method: String, params: [String: Any]) -> Bool {
        guard let names = Self.parameters[method], params.keys.allSatisfy(names.contains) else { return false }
        switch method {
        case "mobile.events.subscribe":
            guard let topics = params["topics"] as? [String], !topics.isEmpty else { return false }
            return topics.allSatisfy(eventTopics.contains)
        case "workspace.action":
            let action = params["action"] as? String
            return action == "rename" || action == "clear_name"
        default:
            return true
        }
    }
}
