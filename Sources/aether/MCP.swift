import Foundation

private let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

private let instructions = """
aether is the user's tiling window manager. Each monitor shows one workspace; windows of other workspaces are parked off screen. \
Rules: never put windows on, or switch away from, the workspace the user is on unless they ask. \
To open an app, call open_app: it lands on an empty hidden workspace and returns its window_id. \
Address windows by window_id, never by 'the focused window'. \
Windows on hidden workspaces still work through accessibility actions; if you must click by screen coordinates, call focus_window, do the work, then switch_workspace back to previous_workspace. \
Close the windows you opened when you are done, and never close the user's windows.
"""

private struct ArgumentError: Error {
    let message: String
}

private struct Tool {
    let name: String
    let description: String
    let properties: [String: [String: Any]]
    let required: [String]
    /// Turns validated arguments into the socket line.
    let line: ([String: Any]) throws -> String

    var listing: [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false] as [String: Any]]
    }
}

private let stringProperty: (String) -> [String: Any] = { ["type": "string", "description": $0] }
private let windowIdProperty: [String: Any] = ["type": "integer", "minimum": 1, "description": "Window id from list_windows or open_app."]

/// Names and app strings go on one socket line, so a newline would smuggle in a second command.
/// The server splits that line on spaces, so only the app, which is the rest of the line, may have them.
private func text(_ args: [String: Any], _ key: String, spaces: Bool = false) throws -> String {
    guard let value = args[key] as? String, !value.isEmpty else {
        throw ArgumentError(message: "\(key) is required and must be a non-empty string")
    }
    guard !value.contains("\n"), !value.contains("\r") else {
        throw ArgumentError(message: "\(key) must not contain a newline")
    }
    guard spaces || !value.contains(" ") else {
        throw ArgumentError(message: "\(key) must not contain spaces")
    }
    return value
}

private func optionalText(_ args: [String: Any], _ key: String) throws -> String? {
    args[key] == nil ? nil : try text(args, key)
}

private func windowId(_ args: [String: Any]) throws -> Int {
    // JSONSerialization decodes numbers as NSNumber, which also bridges booleans.
    guard let number = args["window_id"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          let id = Int(exactly: number.doubleValue), id > 0 else {
        throw ArgumentError(message: "window_id is required and must be a positive integer")
    }
    return id
}

private let tools: [Tool] = [
    Tool(name: "list_workspaces",
         description: "List every workspace with whether it is focused, visible on a monitor, and how many windows it has.",
         properties: [:], required: []) { _ in "list-workspaces --json" },
    Tool(name: "list_windows",
         description: "List windows with id, workspace, app, bundle id, title, focused and visible. Optionally only those of one workspace.",
         properties: ["workspace": stringProperty("Only list windows of this workspace.")], required: []) { args in
        try optionalText(args, "workspace").map { "list-windows --workspace \($0) --json" } ?? "list-windows --json"
    },
    Tool(name: "open_app",
         description: "Open a new window of an app on an empty hidden workspace (or the given one) without touching the user's workspace or focus. Waits for the window and returns its window_id and workspace. Use this instead of launching apps yourself.",
         properties: ["app": stringProperty("App name like \"Google Chrome\", a bundle id, or a .app path."),
                      "workspace": stringProperty("Open on this workspace instead of an empty hidden one.")],
         required: ["app"]) { args in
        let app = try text(args, "app", spaces: true)
        return try optionalText(args, "workspace").map { "open-app --workspace \($0) \(app)" } ?? "open-app \(app)"
    },
    Tool(name: "move_window",
         description: "Move a window to a workspace.",
         properties: ["window_id": windowIdProperty, "workspace": stringProperty("Destination workspace name.")],
         required: ["window_id", "workspace"]) { args in
        "move-node-to-workspace --window-id \(try windowId(args)) \(try text(args, "workspace"))"
    },
    Tool(name: "focus_window",
         description: "Focus a window. This switches the user's monitor to that window's workspace, so only use it when you must click by screen coordinates. Switch back right after with switch_workspace(previous_workspace from the reply).",
         properties: ["window_id": windowIdProperty], required: ["window_id"]) { args in
        "focus --window-id \(try windowId(args))"
    },
    Tool(name: "switch_workspace",
         description: "Switch the focused monitor to a workspace. Use it to return to previous_workspace after focus_window.",
         properties: ["name": stringProperty("Workspace name.")], required: ["name"]) { args in
        "workspace --exact \(try text(args, "name"))"
    },
    Tool(name: "close_window",
         description: "Close a window you opened. Never close the user's windows.",
         properties: ["window_id": windowIdProperty], required: ["window_id"]) { args in
        "close --window-id \(try windowId(args))"
    },
]

/// MCP over JSON-RPC 2.0. `request` is the socket transport, injected so tests can fake it.
struct MCPServer {
    let request: (String) -> (code: Int32, output: String)?

    /// The response for `message`, or nil for a notification.
    func handle(_ message: [String: Any]) -> [String: Any]? {
        guard let id = message["id"] else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        switch message["method"] as? String {
        case "initialize":
            let requested = params["protocolVersion"] as? String ?? ""
            return result(id, ["protocolVersion": supportedVersions.contains(requested) ? requested : supportedVersions[0],
                               "capabilities": ["tools": [String: Any]()],
                               "serverInfo": ["name": "aether", "version": "1.0"],
                               "instructions": instructions])
        case "ping":
            return result(id, [:])
        case "tools/list":
            return result(id, ["tools": tools.map(\.listing)])
        case "tools/call":
            return result(id, call(params["name"] as? String, params["arguments"] as? [String: Any] ?? [:]))
        default:
            return rpcError(id, -32601, "Method not found")
        }
    }

    private func call(_ name: String?, _ args: [String: Any]) -> [String: Any] {
        guard let tool = tools.first(where: { $0.name == name }) else {
            return content("Unknown tool: \(name ?? "(none)")", isError: true)
        }
        let line: String
        do { line = try tool.line(args) } catch let error as ArgumentError {
            return content(error.message, isError: true)
        } catch { return content("\(error)", isError: true) }
        guard let reply = request(line) else { return content("aether is not running", isError: true) }
        let output = reply.output.hasSuffix("\n") ? String(reply.output.dropLast()) : reply.output
        return content(output, isError: reply.code != 0)
    }

    private func content(_ text: String, isError: Bool) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": isError]
    }

    private func result(_ id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }
}

func rpcError(_ id: Any, _ code: Int, _ message: String) -> [String: Any] {
    ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
}

/// Serves MCP on stdin/stdout until EOF. Only protocol messages may reach stdout.
func runMCP() -> Never {
    let server = MCPServer(request: { requestServer($0) })
    func write(_ response: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: response, options: [.withoutEscapingSlashes]) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }
    while let line = readLine(strippingNewline: true) {
        if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)), let message = object as? [String: Any] else {
            write(rpcError(NSNull(), -32700, "Parse error"))
            continue
        }
        if let response = server.handle(message) { write(response) }
    }
    exit(0)
}
