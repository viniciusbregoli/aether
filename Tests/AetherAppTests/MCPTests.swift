import Foundation
import Testing
@testable import aether

private final class Transport {
    var lines: [String] = []
    var reply: (code: Int32, output: String)? = (0, "ok\n")
    var server: MCPServer { MCPServer(request: { self.lines.append($0); return self.reply }) }
}

private func message(_ method: String, _ params: [String: Any] = [:], id: Any? = 1) -> [String: Any] {
    var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
    if let id { message["id"] = id }
    return message
}

private func callTool(_ transport: Transport, _ name: String, _ arguments: [String: Any] = [:]) -> (text: String, isError: Bool) {
    let response = transport.server.handle(message("tools/call", ["name": name, "arguments": arguments]))
    let result = response?["result"] as? [String: Any]
    let content = result?["content"] as? [[String: Any]]
    return (content?.first?["text"] as? String ?? "", result?["isError"] as? Bool ?? false)
}

@Test func initializeEchoesKnownVersionsAndFallsBackOtherwise() {
    let server = Transport().server
    for version in ["2025-06-18", "2025-03-26", "2024-11-05", "1999-01-01"] {
        let result = server.handle(message("initialize", ["protocolVersion": version]))?["result"] as? [String: Any]
        #expect(result?["protocolVersion"] as? String == (version == "1999-01-01" ? "2025-06-18" : version))
        #expect((result?["serverInfo"] as? [String: Any])?["name"] as? String == "aether")
        #expect((result?["capabilities"] as? [String: Any])?["tools"] != nil)
        #expect((result?["instructions"] as? String)?.isEmpty == false)
    }
}

@Test func toolsListHasTheSevenTools() {
    let result = Transport().server.handle(message("tools/list"))?["result"] as? [String: Any]
    let tools = result?["tools"] as? [[String: Any]] ?? []
    #expect(tools.compactMap { $0["name"] as? String } == ["list_workspaces", "list_windows", "open_app", "move_window", "focus_window", "switch_workspace", "close_window"])
    for tool in tools {
        let schema = tool["inputSchema"] as? [String: Any]
        #expect(schema?["type"] as? String == "object")
        #expect(schema?["additionalProperties"] as? Bool == false)
        #expect((tool["description"] as? String)?.isEmpty == false)
    }
}

@Test func toolsBuildTheSocketLine() {
    let transport = Transport()
    _ = callTool(transport, "list_workspaces")
    _ = callTool(transport, "list_windows")
    _ = callTool(transport, "list_windows", ["workspace": "2"])
    _ = callTool(transport, "open_app", ["app": "Google Chrome"])
    _ = callTool(transport, "open_app", ["app": "Google Chrome", "workspace": "web"])
    _ = callTool(transport, "move_window", ["window_id": 42, "workspace": "3"])
    _ = callTool(transport, "focus_window", ["window_id": 42])
    _ = callTool(transport, "switch_workspace", ["name": "1"])
    _ = callTool(transport, "close_window", ["window_id": 42])
    #expect(transport.lines == [
        "list-workspaces --json",
        "list-windows --json",
        "list-windows --workspace 2 --json",
        "open-app Google Chrome",
        "open-app --workspace web Google Chrome",
        "move-node-to-workspace --window-id 42 3",
        "focus --window-id 42",
        "workspace --exact 1",
        "close --window-id 42",
    ])
}

@Test func invalidArgumentsAreToolErrorsAndSendNothing() {
    let transport = Transport()
    let bad: [(String, [String: Any])] = [
        ("open_app", [:]),
        ("open_app", ["app": "Chrome\nquit"]),
        ("open_app", ["app": "Chrome", "workspace": "a\nb"]),
        ("move_window", ["window_id": 1]),
        ("move_window", ["window_id": 0, "workspace": "2"]),
        ("focus_window", ["window_id": "7"]),
        ("focus_window", ["window_id": 1.5]),
        ("focus_window", ["window_id": true]),
        ("close_window", [:]),
        ("switch_workspace", ["name": ""]),
        ("switch_workspace", ["name": "1 quit"]),
        ("list_windows", ["workspace": "my desk"]),
        ("no_such_tool", [:]),
    ]
    for (name, arguments) in bad {
        let reply = callTool(transport, name, arguments)
        #expect(reply.isError, "\(name) \(arguments)")
        #expect(!reply.text.isEmpty)
    }
    #expect(transport.lines.isEmpty)
    #expect(callTool(transport, "focus_window", ["window_id": 7.0]).isError == false)
    #expect(transport.lines == ["focus --window-id 7"])
}

@Test func transportFailuresAndExitCodesBecomeErrorResults() {
    let transport = Transport()
    transport.reply = nil
    let down = callTool(transport, "list_workspaces")
    #expect(down.isError && down.text == "aether is not running")

    transport.reply = (1, "no such window\n")
    let failed = callTool(transport, "close_window", ["window_id": 9])
    #expect(failed.isError && failed.text == "no such window")

    transport.reply = (0, "{\"a\":1}\n")
    let ok = callTool(transport, "list_workspaces")
    #expect(!ok.isError && ok.text == "{\"a\":1}")
}

@Test func notificationsGetNoResponseAndUnknownMethodsAreRejected() {
    let server = Transport().server
    #expect(server.handle(message("notifications/initialized", id: nil)) == nil)
    #expect(server.handle(message("anything", id: nil)) == nil)
    #expect((server.handle(message("ping"))?["result"] as? [String: Any])?.isEmpty == true)
    let error = server.handle(message("nope", id: "x"))?["error"] as? [String: Any]
    #expect(error?["code"] as? Int == -32601)
}
