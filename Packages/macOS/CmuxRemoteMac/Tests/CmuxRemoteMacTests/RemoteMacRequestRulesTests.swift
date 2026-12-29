import Foundation
import Testing

@testable import CmuxRemoteMac

@Suite struct RemoteMacRequestRulesTests {
    /// A method with every parameter the list names for it, as JSON so the values
    /// have the types that the host reads from the wire.
    struct Request: Sendable, CustomTestStringConvertible {
        let method: String
        let json: String
        var testDescription: String { method }

        func params() throws -> [String: Any] {
            let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
            return try #require(object as? [String: Any])
        }
    }

    private static let surface = #""workspace_id": "w", "surface_id": "s""#
    private static let viewer = #"""
    "client_id": "c", "viewport_columns": 80, "viewport_rows": 24, "viewport_generation": 3,
    "device_kind": "mac", "device_name": "Laptop", "device_id": "d"
    """#

    static let mirroring: [Request] = [
        Request(method: "mobile.host.status", json: "{}"),
        Request(method: "mobile.events.probe", json: #"{"client_id": "c", "stream_id": "e"}"#),
        Request(
            method: "mobile.events.subscribe",
            json: #"{"client_id": "c", "stream_id": "e", "topics": ["terminal.bytes", "workspace.updated"]}"#
        ),
        Request(method: "mobile.sync.fetch", json: #"{"collections": [{"id": "workspaces", "rev": 2}]}"#),
        Request(method: "mobile.terminal.create", json: #"{"workspace_id": "w"}"#),
        Request(method: "mobile.terminal.close", json: "{\(surface)}"),
        Request(method: "mobile.terminal.rename", json: #"{"surface_id": "s", "title": "t"}"#),
        Request(method: "mobile.terminal.input", json: "{\(surface), \"text\": \"ls\", \"client_id\": \"c\"}"),
        Request(method: "mobile.terminal.replay", json: "{\(surface), \(viewer)}"),
        Request(
            method: "mobile.terminal.viewport",
            json: "{\(surface), \(viewer), \"counts_override\": null, \"clear\": true}"
        ),
        Request(method: "mobile.terminal.reattach", json: "{\(surface), \(viewer), \"as_viewer\": false}"),
        Request(method: "mobile.terminal.size_policy.set", json: "{\(surface), \"policy\": {\"mode\": \"smallest\"}}"),
        Request(
            method: "mobile.terminal.participant.disconnect",
            json: "{\(surface), \"participant_id\": \"p\", \"client_id\": \"c\"}"
        ),
        Request(method: "workspace.create", json: #"{"title": "t", "focus": false, "group_id": "g"}"#),
        Request(method: "workspace.close", json: #"{"workspace_id": "w"}"#),
        Request(method: "workspace.action", json: #"{"workspace_id": "w", "action": "rename", "title": "t"}"#),
        Request(method: "device.workspace.layout", json: #"{"workspace_id": "w"}"#),
        Request(
            method: "device.workspace.layout.apply",
            json: #"{"workspace_id": "w", "request_id": "r", "base_revision": 4, "layout": {}}"#
        ),
        Request(
            method: "device.workspace.terminal.create",
            json: #"{"workspace_id": "w", "request_id": "r", "source_surface_id": "s", "direction": "right"}"#
        ),
        Request(method: "notification.feed.list", json: "{}"),
        Request(method: "notification.feed.mark_read", json: #"{"notification_ids": ["n"]}"#)
    ]

    private let rules = RemoteMacRequestRules(eventTopics: ["terminal.bytes", "workspace.updated"])

    /// A second copy of the list, written out on purpose. Widening what a paired
    /// Mac can request needs a security decision, so whoever adds a method or a
    /// parameter has to change this test on purpose too.
    @Test func listsExactlyTheDecidedRequests() {
        let surface = ["workspace_id", "surface_id"]
        let viewer = surface + [
            "client_id", "viewport_columns", "viewport_rows", "viewport_generation",
            "device_kind", "device_name", "device_id"
        ]
        let decided: [String: [String]] = [
            "mobile.host.status": [],
            "mobile.events.probe": ["client_id", "stream_id"],
            "mobile.events.subscribe": ["client_id", "stream_id", "topics"],
            "mobile.sync.fetch": ["collections"],
            "mobile.terminal.create": ["workspace_id"],
            "mobile.terminal.close": ["workspace_id", "surface_id"],
            "mobile.terminal.rename": ["surface_id", "title"],
            "mobile.terminal.input": ["workspace_id", "surface_id", "text", "client_id"],
            "mobile.terminal.replay": viewer,
            "mobile.terminal.viewport": viewer + ["counts_override", "clear"],
            "mobile.terminal.reattach": viewer + ["as_viewer"],
            "mobile.terminal.size_policy.set": ["workspace_id", "surface_id", "policy"],
            "mobile.terminal.participant.disconnect": ["workspace_id", "surface_id", "participant_id", "client_id"],
            "workspace.create": ["title", "focus", "group_id"],
            "workspace.close": ["workspace_id"],
            "workspace.action": ["workspace_id", "action", "title"],
            "device.workspace.layout": ["workspace_id"],
            "device.workspace.layout.apply": ["workspace_id", "request_id", "base_revision", "layout"],
            "device.workspace.terminal.create": ["workspace_id", "request_id", "source_surface_id", "direction"],
            "notification.feed.list": [],
            "notification.feed.mark_read": ["notification_ids"]
        ]
        #expect(RemoteMacRequestRules.parameters == decided.mapValues(Set.init))
    }

    @Test(arguments: mirroring)
    func allowsWhatMirroringSends(_ request: Request) throws {
        #expect(rules.allows(method: request.method, params: try request.params()))
    }

    @Test(arguments: mirroring)
    func refusesAnExtraParameter(_ request: Request) throws {
        var params = try request.params()
        params["command"] = "id"
        #expect(!rules.allows(method: request.method, params: params))
    }

    @Test(arguments: [
        ("mobile.terminal.replay", "counts_override"),
        ("mobile.terminal.replay", "clear"),
        ("mobile.terminal.replay", "as_viewer"),
        ("mobile.terminal.viewport", "as_viewer"),
        ("mobile.terminal.reattach", "counts_override"),
        ("mobile.terminal.reattach", "clear"),
        ("mobile.terminal.create", "surface_id"),
        ("mobile.terminal.rename", "workspace_id"),
        ("workspace.create", "workspace_id")
    ])
    func refusesAParameterOfAnotherRequest(method: String, parameter: String) {
        #expect(!rules.allows(method: method, params: [parameter: "x"]))
    }

    /// Where a new workspace goes and what runs in it is up to the host.
    @Test(arguments: [
        "cwd", "working_directory", "command", "initial_command", "placement", "group_placement", "group_reference",
        "group_reference_workspace_id", "window_id"
    ])
    func refusesOtherOptionsForANewWorkspace(_ parameter: String) {
        #expect(rules.allows(method: "workspace.create", params: ["title": "t", "focus": true, "group_id": "g"]))
        #expect(!rules.allows(method: "workspace.create", params: ["group_id": "g", parameter: "x"]))
    }

    @Test(arguments: [
        #""set_color""#, #""pin""#, #""Rename""#, #""RENAME""#, #"" rename""#, #""clear-name""#,
        "1", #"["rename"]"#, "null", nil
    ])
    func refusesOtherActions(_ action: String?) throws {
        let field = action.map { #", "action": \#($0)"# } ?? ""
        let json = #"{"workspace_id": "w"\#(field)}"#
        let params = try Request(method: "workspace.action", json: json).params()
        #expect(!rules.allows(method: "workspace.action", params: params))
    }

    @Test func allowsClearingAName() {
        #expect(rules.allows(method: "workspace.action", params: ["workspace_id": "w", "action": "clear_name"]))
    }

    @Test(arguments: [
        #"{"topics": ["terminal.bytes", "chat.message", "workspace.updated"]}"#,
        #"{"topics": []}"#,
        #"{"topics": "terminal.bytes"}"#,
        #"{"topics": ["terminal.bytes", 1]}"#,
        #"{"topics": null}"#,
        #"{"client_id": "c", "stream_id": "e"}"#
    ])
    func refusesOtherTopics(_ json: String) throws {
        let params = try Request(method: "mobile.events.subscribe", json: json).params()
        #expect(!rules.allows(method: "mobile.events.subscribe", params: params))
    }

    @Test(arguments: [
        "mobile.chat.send", "feed.permission.reply", "mobile.terminal.paste_image",
        "mobile.terminal.artifact.fetch", "mobile.browser.navigate", "phone_push.keys.exchange",
        "mobile.rpc.methods", "terminal.input", "Mobile.Host.Status", "mobile.host.status ", "", "made.up"
    ])
    func refusesEverythingElse(_ method: String) {
        #expect(!rules.allows(method: method, params: [:]))
    }
}
